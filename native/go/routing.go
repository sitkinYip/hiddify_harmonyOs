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

var bundledRules = map[string][]string{
	"cn": {"geosite-cn.srs", "geoip-cn.srs", "geosite-cn-extra.srs"},
	"ads": {"geosite-ads.srs", "geosite-ads-extra.srs", "geosite-malware.srs", "geosite-phishing.srs",
		"geosite-cryptominers.srs", "geoip-malware.srs", "geoip-phishing.srs"},
	"system": {"geosite-huawei.srs"},
	"ir":     {"geosite-ir.srs", "geoip-ir.srs"},
	"ru":     {"geosite-ru.srs", "geoip-ru.srs"},
	// The upstream geosite entries for these countries point to unrelated
	// Iranian or Russian lists. Use only the correct ccTLD and country IPs.
	"af": {"geoip-af.srs"},
	"br": {"geoip-br.srs"},
	"id": {"geoip-id.srs"},
	"tr": {"geoip-tr.srs"},
}

func (s settings) libraryVersion(group string) string {
	switch group {
	case "cn":
		return s.CNRevision
	case "ads":
		return s.AdsRevision
	default:
		return s.LibraryRevisions[group]
	}
}

func (s settings) validRuleSets() bool {
	if !slices.Contains([]string{"", "cn", "ir", "ru", "af", "br", "id", "tr", "other"}, s.RouteRegion) {
		return false
	}
	for group, version := range s.LibraryRevisions {
		if bundledRules[group] == nil || group == "cn" || group == "ads" || !builtinRevision.MatchString(version) {
			return false
		}
	}
	if len(s.RuleOrder) > 148 || len(s.RuleChoices) > 512 {
		return false
	}
	for _, r := range s.Rules {
		if len(r.ProxyFilter) > 512 || !r.validOwnerRule() ||
			(r.Enabled && len(r.PackageNames) > 0 && (s.Serverless || s.ServiceMode != "tun")) {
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

func dnsServer(value, tag string) fields {
	if value == "local" {
		// newBootstrap is bound to the current physical Network Kit network.
		// Never point a local transport back at the VPN's virtual DNS address.
		return fields{"type": "local", "tag": tag}
	}
	preset, found := resolvers[value]
	addr, name, path, port := preset[0], preset[1], "/dns-query", uint64(443)
	kind := "https"
	if !found {
		bare := !strings.Contains(value, "://")
		if bare {
			if ip, err := netip.ParseAddr(value); err == nil && ip.Is6() {
				value = "[" + ip.String() + "]"
			}
			value = "udp://" + value
		}
		u, err := url.Parse(value)
		if err != nil || len(value) > 2048 || u.User != nil || u.Hostname() == "" ||
			strings.ContainsAny(value, "?#") || strings.HasSuffix(u.Host, ":") || strings.IndexFunc(value, unicode.IsSpace) >= 0 ||
			strings.IndexFunc(u.Path, unicode.IsControl) >= 0 {
			return nil
		}
		kind = u.Scheme
		switch kind {
		case "udp", "tcp":
			port = 53
		case "tls", "quic":
			port = 853
		case "https":
		default:
			return nil
		}
		if kind != "https" && u.Path != "" {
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
			if ip.Zone() != "" || ip.Is6() != strings.HasPrefix(u.Host, "[") {
				return nil
			}
		} else {
			if bare || strings.Trim(addr, "0123456789.") == "" {
				return nil
			}
			addr, err = idna.Lookup.ToASCII(strings.TrimSuffix(addr, "."))
			if err != nil || addr == "" || len(addr) > 253 || strings.HasPrefix(addr, ".") || strings.Contains(addr, "..") ||
				strings.ContainsAny(u.Host, "[]") {
				return nil
			}
		}
		name = addr
	}
	result := fields{"tag": tag, "type": kind, "server": addr, "server_port": port}
	if kind == "https" || kind == "quic" || kind == "tls" {
		result["tls"] = fields{"enabled": true, "server_name": name}
	}
	if kind == "https" {
		result["path"] = path
	}
	if tag == "remote" {
		// Resolve a remote server name through the selected proxy.
		result["detour"] = selectedTag
	} else if _, err := netip.ParseAddr(addr); err != nil {
		// Only the resolver's own name is bootstrapped on the physical network.
		result["domain_resolver"] = "bootstrap"
	}
	return result
}

// Keep custom endpoints and local DNS pinned. Never silently send their
// questions to other providers, even if a preset is allowed to fall back.
func (s settings) groupAddress(remote bool) string {
	value := s.DirectDNS
	if remote {
		value = s.DNS
	}
	if preset, ok := resolvers[value]; ok {
		return "https://" + preset[0] + "/dns-query"
	}
	switch value {
	case "tcp://1.1.1.1", "https://1.1.1.1/dns-query", "https://dns.cloudflare.com/dns-query":
		return value
	case "tcp://8.8.8.8", "tcp://4.4.2.2":
		if remote {
			return value
		}
	case "https://223.5.5.5/dns-query", "udp://223.5.5.5", "udp://1.1.1.1", "udp://1.1.1.2",
		"4.4.2.2", "8.8.8.8", "1.1.1.1":
		if !remote {
			return value
		}
	}
	return ""
}

// Like v6.2.1 withResolveDestination, preserve early decisions by name,
// protocol and port. The loaded sets have generated tags, so use their
// validated IP sections instead of guessing from a file name.
func (p *routingPolicy) resolveBeforeIP(s settings) {
	ipTags := make(map[string]bool)
	for _, tags := range p.loaded {
		for _, tag := range tags.route {
			if tag != tags.dns {
				ipTags[tag] = true
			}
		}
	}
	for i, route := range p.routes {
		byIP := route["ip_cidr"] != nil || route["ip_is_private"] == true
		if sets, ok := route["rule_set"].([]string); ok {
			for _, tag := range sets {
				byIP = byIP || ipTags[tag]
			}
		}
		if byIP {
			mode := s.IPv6Mode
			if !s.IPv6 {
				mode = "ipv4_only"
			}
			p.routes = slices.Insert(p.routes, i, fields{"action": "resolve", "strategy": option.DomainStrategy(strategies[mode])})
			return
		}
	}
}

type routingPolicy struct {
	loaded      map[string]policyTags
	routes, dns []fields
	sets        []option.RuleSet
	protocols   []string
	ownerSniff  []string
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
	var rules []fields
	// App-specific domains are deliberately absent from the shared DNS
	// policy. Inspect these owners on any port, including QUIC on UDP.
	if len(p.ownerSniff) != 0 {
		names := slices.Clone(p.ownerSniff)
		slices.Sort(names)
		rules = append(rules, fields{"inbound": "vpn", "package_name": slices.Compact(names),
			"network": []string{"tcp", "udp"}, "action": "sniff",
			"sniffer": []string{"tls", "http", "quic"}, "timeout": "300ms"})
	}
	rules = append(rules, tcp)
	if hasDomains {
		rules = append(rules, fields{"network": "udp", "port": 443, "action": "sniff", "sniffer": []string{"quic"}, "timeout": "300ms"})
	}
	return rules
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
	// A user's blocked app may visit the same sites. In owner mode only
	// requests identified by the VPN extension as our own get this exception.
	probe := fields{"domain": tunnelProbeHosts, "port": 443, "network": "tcp"}
	if len(s.ownerPackages()) != 0 {
		probe["inbound"], probe["package_name"] = "vpn", []string{ownerToken(ownerSelf)}
	}
	p.routes = append(p.routes, routeAction(probe, "proxy"))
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
				if !p.addLibrary(ctx, s, root, "system", "direct", directResolver) {
					return false
				}
			}
		case "builtin:blockAds":
			if s.BlockAds && !p.addLibrary(ctx, s, root, "ads", "block", directResolver) {
				return false
			}
		case "builtin:bypassRegion":
			if !s.CNDirect || s.RouteRegion == "other" {
				continue
			}
			region := s.RouteRegion
			if region == "" {
				region = "cn"
			}
			if slices.Contains([]string{"af", "br", "id", "tr"}, region) {
				suffixes := []string{region}
				p.routes = append(p.routes, routeAction(fields{"domain_suffix": suffixes}, "direct"))
				p.addDNS(fields{"domain_suffix": suffixes}, "direct", directResolver)
			}
			if !p.addLibrary(ctx, s, root, region, "direct", directResolver) {
				return false
			}
		}
	}
	return true
}

func (p *routingPolicy) addLibrary(ctx context.Context, s settings, root, group, outbound, directResolver string) bool {
	for _, name := range bundledRules[group] {
		if name == "geosite-cn-extra.srs" {
			// Broad suffixes in the extra set overlap overseas lists.
			exceptions := []string{"c.mi.com", "ru.ccb.com", "shortconn.im.qcloud.com"}
			p.routes = append(p.routes, routeAction(fields{"domain_suffix": exceptions}, "proxy"))
			p.addDNS(fields{"domain_suffix": exceptions}, "proxy", directResolver)
		}
		if !p.addSet(ctx, root, builtinSet(s.libraryVersion(group), name, outbound), directResolver) {
			return false
		}
	}
	return len(bundledRules[group]) != 0
}

func (s settings) resolveSet(ref string) (policySet, bool) {
	for group, names := range bundledRules {
		if slices.Contains(names, ref) {
			return builtinSet(s.libraryVersion(group), ref, ""), true
		}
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
	} else if len(r.PackageNames) != 0 && strings.TrimSpace(r.ProxyFilter) != "" {
		// An explicit source-specific group must not become the main selector.
		return false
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
	// A resolver can serve many applications. A source-app rule must never
	// shadow existing DNS policy or turn a per-app block into global NXDOMAIN.
	if len(match) > 0 && len(r.PackageNames) > 0 {
		p.ownerSniff = append(p.ownerSniff, route["package_name"].([]string)...)
	} else if len(match) > 0 {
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
