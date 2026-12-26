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
	routes, dns []fields
	sets        []option.RuleSet
	protocols   []string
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
	case "direct":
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
	for _, r := range s.Rules {
		if !r.Enabled {
			continue
		}
		route, valid := r.compile()
		if !valid {
			return false
		}
		p.routes = append(p.routes, route)
		p.protocols = append(p.protocols, r.Protocols...)
		match := fields{}
		for _, key := range []string{"domain", "domain_suffix", "domain_keyword", "domain_regex"} {
			if value, found := route[key]; found {
				match[key] = value
			}
		}
		if len(match) > 0 {
			action := r.Outbound
			if route["network"] != nil || len(r.Protocols)+len(r.Ports)+len(r.SourcePorts)+len(r.SourceIPCidrs) > 0 {
				// DNS cannot predict the eventual port, source or application protocol.
				// Keep the lookup tunneled and decide on the actual packet.
				action = "proxy"
			}
			p.addDNS(match, action, directResolver)
		}
	}
	var sources []policySet
	for _, set := range s.RuleSets {
		if set.Enabled {
			sources = append(sources, set)
		}
	}
	if s.BlockAds {
		sources = append(sources, builtinSet(s.AdsRevision, "geosite-ads.srs", "block"),
			builtinSet(s.AdsRevision, "geosite-ads-extra.srs", "block"))
	}
	if s.CNDirect {
		sources = append(sources, builtinSet(s.CNRevision, "geosite-cn.srs", "direct"),
			builtinSet(s.CNRevision, "geoip-cn.srs", "direct"))
	}
	if len(sources) == 0 {
		return true
	}
	info, err := os.Lstat(root)
	if err != nil || !info.IsDir() {
		return false
	}
	for _, set := range sources {
		if !p.addSet(ctx, root, set, directResolver) {
			return false
		}
	}
	if s.CNDirect {
		// SagerNet's broad mi.com, ccb.com and qcloud.com suffixes overlap
		// overseas lists. Keep those conflicts out of the extra direct rules.
		// Explicit user choices, ad blocking and both original Hiddify sets
		// above always win, including for connections with a known CN IP.
		exceptions := []string{"c.mi.com", "ru.ccb.com", "shortconn.im.qcloud.com"}
		p.routes = append(p.routes, routeAction(fields{"domain_suffix": exceptions}, "proxy"))
		p.addDNS(fields{"domain_suffix": exceptions}, "proxy", directResolver)
		return p.addSet(ctx, root, builtinSet(s.CNRevision, "geosite-cn-extra.srs", "direct"), directResolver)
	}
	return true
}

// Freeze each validated snapshot until the next successful reload or close.
// File replacements must not change a decision in progress.
func (p *routingPolicy) addSet(ctx context.Context, root string, set policySet, directResolver string) bool {
	group, valid := loadRuleSource(filepath.Join(root, set.File))
	if !valid {
		return false
	}
	var tags []string
	for i, part := range []option.PlainRuleSet{group.domains, group.ips} {
		if len(part.Rules) == 0 {
			continue
		}
		tag := "hdy-set-" + strconv.Itoa(len(p.sets))
		tags = append(tags, tag)
		opt := option.RuleSet{Type: C.RuleSetTypeInline, Tag: []string{tag}, InlineOptions: part}
		if data := group.compiled[i]; data != nil {
			// hcore.NewService round-trips options through JSON. The binary
			// matcher fields are deliberately omitted by sing-box's encoder.
			path, err := ruleSnapshot(ctx, root, data)
			if err != nil {
				return false
			}
			opt = option.RuleSet{Type: C.RuleSetTypeLocal, Tag: []string{tag}, Format: C.RuleSetFormatBinary, LocalOptions: option.LocalRuleSet{Path: path}}
		}
		p.sets = append(p.sets, opt)
	}
	p.routes = append(p.routes, routeAction(fields{"rule_set": tags}, set.Outbound))
	if len(group.domains.Rules) > 0 {
		p.addDNS(fields{"rule_set": tags[0]}, set.Outbound, directResolver)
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
