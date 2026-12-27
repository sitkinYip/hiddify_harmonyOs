package main

import (
	"context"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"unicode"

	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
	"golang.org/x/net/idna"
)

type policySet struct {
	Enabled        bool
	File, Outbound string
}

var policyFile = regexp.MustCompile("^[A-Za-z0-9_-]{1,96}[.](srs|json)$")
var builtinRevision = regexp.MustCompile("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
var sniffers = []string{C.ProtocolTLS, C.ProtocolHTTP, C.ProtocolQUIC, C.ProtocolDNS,
	C.ProtocolSTUN, C.ProtocolWireGuard, C.ProtocolTailscaleDisco, C.ProtocolBitTorrent,
	C.ProtocolDTLS, C.ProtocolSSH, C.ProtocolRDP, C.ProtocolNTP}

func (s settings) validRuleSets() bool {
	if len(s.RuleOrder) > 148 || len(s.RuleChoices) > 512 {
		return false
	}
	for _, r := range s.Rules {
		if len(r.ProxyFilter) > 512 {
			return false
		}
		for _, ref := range r.RuleSets {
			if _, ok := s.resolveSet(ref); !ok {
				return false
			}
		}
	}
	for _, c := range s.RuleChoices {
		if c.Filter == "" || len(c.Filter) > 512 || len(c.Node) > 1024 || !slices.Contains([]string{"auto", "balance", "node"}, c.Mode) {
			return false
		}
	}
	if len(s.RuleSets) > 16 || s.CNRevision != "" && !builtinRevision.MatchString(s.CNRevision) ||
		s.AdsRevision != "" && !builtinRevision.MatchString(s.AdsRevision) {
		return false
	}
	files := make(map[string]bool)
	for _, set := range s.RuleSets {
		if !policyFile.MatchString(set.File) || files[set.File] || !validAction(set.Outbound) {
			return false
		}
		files[set.File] = true
	}
	return true
}

func builtinSet(revision, name, outbound string) policySet {
	if revision != "" {
		name = "builtin-" + revision + "-" + name
	}
	return policySet{File: name, Outbound: outbound}
}

func dohServer(value, tag string) fields {
	preset, found := resolvers[value]
	addr, name, path, port := preset[0], preset[1], "/dns-query", uint64(443)
	if !found {
		u, err := url.Parse(value)
		if err != nil || len(value) > 2048 || u.Scheme != "https" || u.User != nil || u.Hostname() == "" ||
			strings.ContainsAny(value, "?#") || strings.HasSuffix(u.Host, ":") || strings.IndexFunc(value, unicode.IsSpace) >= 0 ||
			strings.IndexFunc(u.Path, unicode.IsControl) >= 0 {
			return nil
		}
		if u.Port() != "" {
			port, err = strconv.ParseUint(u.Port(), 10, 16)
			if err != nil || port == 0 {
				return nil
			}
		}
		if u.Path != "" {
			path = u.EscapedPath()
		}
		addr = u.Hostname()
		if ip, err := netip.ParseAddr(addr); err == nil {
			if ip.Zone() != "" || ip.Is6() && !strings.HasPrefix(u.Host, "[") {
				return nil
			}
		} else {
			addr, err = idna.Lookup.ToASCII(strings.TrimSuffix(addr, "."))
			if err != nil || addr == "" || len(addr) > 253 || strings.HasPrefix(addr, ".") || strings.Contains(addr, "..") ||
				strings.ContainsAny(u.Host, "[]") {
				return nil
			}
		}
		name = addr
	}
	result := fields{"tag": tag, "type": "https", "server": addr, "server_port": port,
		"tls": fields{"enabled": true, "server_name": name}, "path": path}
	if tag == "remote" {
		// Proxy resolves the remote DoH hostname, just as for other destinations.
		result["detour"] = selectedTag
	} else if _, err := netip.ParseAddr(addr); err != nil {
		// Only the resolver's own name is bootstrapped on the physical network.
		result["domain_resolver"] = "bootstrap"
	}
	return result
}

type routingPolicy struct {
	loaded      map[string]policyTags
	routes, dns []fields
	sets        []option.RuleSet
	protocols   []string
}

// Preserve rule order. An earlier direct match must still be able to use
// QUIC. Attach a reject to every proxy match, including a pinned group.
func (p *routingPolicy) rejectProxyQUIC(proxyDefault bool) {
	p.protocols = append(p.protocols, C.ProtocolQUIC)
	out := make([]fields, 0, len(p.routes)+1)
	for _, rule := range p.routes {
		tag, _ := rule["outbound"].(string)
		protocols, _ := rule["protocol"].([]string)
		if tag != "" && tag != directTag && tag != fragmentTag && rule["network"] != "tcp" &&
			(len(protocols) == 0 || slices.Contains(protocols, C.ProtocolQUIC)) {
			match := fields{}
			for key, value := range rule {
				if key != "outbound" {
					match[key] = value
				}
			}
			match["protocol"], match["action"], match["no_drop"] = C.ProtocolQUIC, "reject", true
			out = append(out, match)
		}
		out = append(out, rule)
	}
	if proxyDefault {
		out = append(out, fields{"protocol": C.ProtocolQUIC, "action": "reject", "no_drop": true})
	}
	p.routes = out
}

func (p *routingPolicy) sniffRules() []fields {
	hasDomains := len(p.dns) > 1 // the tunnel probe is always present
	tcp := fields{"network": "tcp", "action": "sniff", "sniffer": []string{"tls", "http"}, "timeout": "300ms"}
	if !hasDomains {
		tcp["port"] = []int{80, 443}
	}
	if len(p.protocols) > 0 {
		names := []string{"tls", "http", "quic"}
		for _, name := range p.protocols {
			if !slices.Contains(names, name) {
				names = append(names, name)
			}
		}
		return []fields{{"network": []string{"tcp", "udp"}, "action": "sniff", "sniffer": names, "timeout": "300ms"}}
	}
	if !hasDomains {
		return []fields{tcp}
	}
	return []fields{tcp, {"network": "udp", "port": 443, "action": "sniff", "sniffer": []string{"quic"}, "timeout": "300ms"}}
}

func (p *routingPolicy) addDNS(match fields, action, directResolver string) {
	switch action {
	case "block":
		match["action"], match["rcode"] = "predefined", 3 // NXDOMAIN, no upstream query
	case "direct", "direct_with_fragment":
		match["server"] = directResolver
	default:
		match["server"] = "remote"
	}
	p.dns = append(p.dns, match)
}

var tunnelProbeHosts = []string{"cp.cloudflare.com", "www.gstatic.com"}

func (p *routingPolicy) compile(ctx context.Context, s settings, dir, directResolver string) bool {
	root := filepath.Join(dir, "rules")
	if !s.validRuleSets() || s.RuleDir != "" && s.RuleDir != root {
		return false
	}
	// These two checks verify the tunnel itself independently of user policy.
	p.routes = append(p.routes, routeAction(fields{"domain": tunnelProbeHosts, "port": 443, "network": "tcp"}, "proxy"))
	p.addDNS(fields{"domain": tunnelProbeHosts}, "proxy", directResolver)
	// Keep the pre-upgrade order when the user has not reordered anything.
	// A user order references stable keys. Never let an unknown id execute
	// somebody else's rule, or a removed rule-set match all destinations.
	type step struct {
		key string
		r   *routeRule
		set *policySet
	}
	var items []step
	for i := range s.Rules {
		r := &s.Rules[i]
		items = append(items, step{key: "rule:" + r.ID, r: r})
	}
	for i := range s.RuleSets {
		set := &s.RuleSets[i]
		items = append(items, step{key: "set:" + set.File, set: set})
	}
	for _, id := range []string{"blockAds", "bypassRegion", "systemDirect", "bypassLan"} {
		items = append(items, step{key: "builtin:" + id})
	}
	if len(s.RuleOrder) > 0 {
		rank := make(map[string]int, len(s.RuleOrder))
		for i, id := range s.RuleOrder {
			rank[id] = i + 1
		}
		slices.SortStableFunc(items, func(a, b step) int {
			left, right := rank[a.key], rank[b.key]
			if left == 0 {
				left = len(rank) + 1
			}
			if right == 0 {
				right = len(rank) + 1
			}
			return left - right
		})
	}
	for _, item := range items {
		if item.r != nil {
			if item.r.Enabled && !p.addRule(ctx, s, *item.r, root, directResolver) {
				return false
			}
			continue
		}
		if item.set != nil {
			if item.set.Enabled && !p.addSet(ctx, root, *item.set, directResolver) {
				return false
			}
			continue
		}
		switch item.key {
		case "builtin:bypassLan":
			if s.BypassLAN {
				p.routes = append(p.routes, routeAction(fields{"ip_is_private": true}, "direct"))
			}
		case "builtin:systemDirect":
			if s.SystemDirect {
				// System updates, account, cloud and push on HarmonyOS.
				suffixes := []string{"hicloud.com", "dbankcloud.com", "dbankcdn.com", "huawei.com", "huawei.cn", "huaweicloud.com"}
				p.routes = append(p.routes, routeAction(fields{"domain_suffix": suffixes}, "direct"))
				p.addDNS(fields{"domain_suffix": suffixes}, "direct", directResolver)
			}
		case "builtin:blockAds":
			if !s.BlockAds {
				continue
			}
			for _, file := range []string{"geosite-ads.srs", "geosite-ads-extra.srs"} {
				if !p.addSet(ctx, root, builtinSet(s.AdsRevision, file, "block"), directResolver) {
					return false
				}
			}
		case "builtin:bypassRegion":
			if !s.CNDirect {
				continue
			}
			for _, file := range []string{"geosite-cn.srs", "geoip-cn.srs"} {
				if !p.addSet(ctx, root, builtinSet(s.CNRevision, file, "direct"), directResolver) {
					return false
				}
			}
			// Broad suffixes in the extra set overlap overseas lists.
			exceptions := []string{"c.mi.com", "ru.ccb.com", "shortconn.im.qcloud.com"}
			p.routes = append(p.routes, routeAction(fields{"domain_suffix": exceptions}, "proxy"))
			p.addDNS(fields{"domain_suffix": exceptions}, "proxy", directResolver)
			if !p.addSet(ctx, root, builtinSet(s.CNRevision, "geosite-cn-extra.srs", "direct"), directResolver) {
				return false
			}
		}
	}
	return true
}

func (s settings) resolveSet(ref string) (policySet, bool) {
	switch ref {
	case "geosite-ads.srs", "geosite-ads-extra.srs":
		return builtinSet(s.AdsRevision, ref, ""), true
	case "geosite-cn.srs", "geoip-cn.srs", "geosite-cn-extra.srs":
		return builtinSet(s.CNRevision, ref, ""), true
	}
	for _, set := range s.RuleSets {
		if set.File == ref {
			return set, true
		}
	}
	return policySet{}, false
}

func (p *routingPolicy) addRule(ctx context.Context, s settings, r routeRule, root, directResolver string) bool {
	route, valid := r.compile()
	if !valid {
		return false
	}
	if pool := s.pools[strings.TrimSpace(r.ProxyFilter)]; r.Outbound == "proxy" && pool != nil {
		route["outbound"] = pool.target
	}
	match := fields{}
	for _, key := range []string{"domain", "domain_suffix", "domain_keyword", "domain_regex"} {
		if value, found := route[key]; found {
			match[key] = value
		}
	}
	var all, dns []string
	for _, ref := range r.RuleSets {
		set, found := s.resolveSet(ref)
		if !found {
			return false
		}
		tags, ok := p.loadTags(ctx, root, set.File)
		if !ok {
			return false
		}
		all = append(all, tags.route...)
		if tags.dns != "" {
			dns = append(dns, tags.dns)
		}
	}
	if len(all) > 0 {
		route["rule_set"] = all
	}
	if len(dns) > 0 {
		match["rule_set"] = dns
	}
	p.routes = append(p.routes, route)
	p.protocols = append(p.protocols, r.Protocols...)
	if len(match) > 0 {
		action := r.Outbound
		if route["network"] != nil || len(r.Protocols)+len(r.Ports)+len(r.SourcePorts)+len(r.SourceIPCidrs) > 0 {
			// A DNS query cannot prove a connection's ports or protocol.
			action = "proxy"
		}
		p.addDNS(match, action, directResolver)
	}
	return true
}

type policyTags struct {
	route []string
	dns   string
}

// Freeze a validated snapshot once even when several rules use the same set.
func (p *routingPolicy) loadTags(ctx context.Context, root, file string) (policyTags, bool) {
	if t, ok := p.loaded[file]; ok {
		return t, true
	}
	var tags policyTags
	info, err := os.Lstat(root)
	if err != nil || !info.IsDir() || !policyFile.MatchString(file) {
		return tags, false
	}
	group, valid := loadRuleSource(filepath.Join(root, file))
	if !valid {
		return tags, false
	}
	for i, part := range []option.PlainRuleSet{group.domains, group.ips} {
		if len(part.Rules) == 0 {
			continue
		}
		tag := "hdy-set-" + strconv.Itoa(len(p.sets))
		tags.route = append(tags.route, tag)
		if i == 0 {
			tags.dns = tag
		}
		opt := option.RuleSet{Type: C.RuleSetTypeInline, Tag: []string{tag}, InlineOptions: part}
		if data := group.compiled[i]; data != nil {
			path, err := ruleSnapshot(ctx, root, data)
			if err != nil {
				return tags, false
			}
			opt = option.RuleSet{Type: C.RuleSetTypeLocal, Tag: []string{tag}, Format: C.RuleSetFormatBinary, LocalOptions: option.LocalRuleSet{Path: path}}
		}
		p.sets = append(p.sets, opt)
	}
	if len(tags.route) == 0 {
		return tags, false
	}
	if p.loaded == nil {
		p.loaded = make(map[string]policyTags)
	}
	p.loaded[file] = tags
	return tags, true
}

func (p *routingPolicy) addSet(ctx context.Context, root string, set policySet, directResolver string) bool {
	tags, valid := p.loadTags(ctx, root, set.File)
	if !valid {
		return false
	}
	p.routes = append(p.routes, routeAction(fields{"rule_set": tags.route}, set.Outbound))
	if tags.dns != "" {
		p.addDNS(fields{"rule_set": tags.dns}, set.Outbound, directResolver)
	}
	return true
}

func ruleSnapshot(ctx context.Context, root string, data []byte) (string, error) {
	file, err := os.CreateTemp(root, ".session-*.srs")
	if err != nil {
		return "", err
	}
	path := file.Name()
	_, writeErr := file.Write(data)
	closeErr := file.Close()
	if writeErr != nil || closeErr != nil {
		os.Remove(path)
		if writeErr != nil {
			return "", writeErr
		}
		return "", closeErr
	}
	context.AfterFunc(ctx, func() { os.Remove(path) })
	return path, nil
}
