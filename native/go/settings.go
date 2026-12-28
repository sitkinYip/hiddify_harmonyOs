package main

import (
	"context"
	"encoding/json"
	"net/netip"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"unicode"

	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/sagernet/sing-box/option"
	"golang.org/x/net/idna"
)

// App inclusion and exclusion belong to Network Kit. The core only consumes
// packet routing, DNS, interface and probe options from the same document.
type settings struct {
	ServiceMode, LanSharingPassword         string
	MixedPort, LanSharingPort               uint16
	EnableMixedPort, AllowConnectionFromLAN bool
	LocalProxyAuth, LocalProxyInVpn         bool
	MemoryLimit                             bool
	LanSharingAllowedIPs                    []string
	KillSwitch                              bool
	Serverless                              bool

	StrictRoute                            bool
	CertificateStore, TunImplementation    string
	MTU                                    int
	IPv6                                   bool
	IPv6Mode                               string
	ResolveDestination, DNSFallback        bool
	BypassLAN                              bool
	Final                                  string
	Rules                                  []routeRule
	RuleOrder                              []string
	RuleChoices                            []ruleChoice
	SystemDirect                           bool
	BlockQuic, ProfileTest                 bool
	IPInfoURL                              string
	pools                                  map[string]*rulePool
	DNS                                    string
	DirectDNS, RuleDir                     string
	DNSStrategy, DirectDNSStrategy         string
	CNRevision, AdsRevision                string
	RouteRegion                            string
	LibraryRevisions                       map[string]string
	FakeDNS                                bool
	SplitDNS, CNDirect, BlockAds           bool
	RuleSets                               []policySet
	TestURL                                string
	TimeoutMs                              int
	IntervalSec                            int
	ToleranceMs                            int
	Concurrency                            int
	BestIndex                              int
	KeepTop                                *keepTopOptions
	AutoMode, BalancerStrategy             string
	AutoRegions                            []string
	PreferSameRegion                       bool
	ResumeRegion                           bool
	preferred                              string // private, parsed from §default§ before stripping the display label
	TransferCheck                          bool
	UploadBytes, DownloadBytes             int
	ChainStatus, ChainProfileID, ChainNode string
	ChainGroup                             bool
	ChainKeepTop                           *keepTopOptions
	ChainMode, ChainConsent, PsiphonRegion string
	Provider                               providerConfiguration
	// Runtime-only. The second profile is read from private storage by ArkTS.
	MainProfileID, ChainContent                                           string
	TLSFragment, TLSMixedSNICase, TLSPadding                              bool
	TLSFragmentPackets, TLSFragmentSize, TLSFragmentSleep, TLSPaddingSize string
}

type routeRule struct {
	PackageNames                                            []string `json:"packageNames,omitempty"`
	ID, ProxyFilter                                         string
	RuleSets                                                []string
	Enabled                                                 bool
	Outbound, Network                                       string
	Domains, DomainSuffixes, DomainKeywords, IPCidrs, Ports []string
	DomainRegexes, SourceIPCidrs, SourcePorts, Protocols    []string
}

type fields = map[string]any

const (
	defaultProbeURL = "https://cp.cloudflare.com/generate_204"
	autoTag         = "#hdy-auto#"
	directTag       = "hdy-direct"
	maxNodes        = 4096
)

var resolvers = map[string][2]string{
	"cloudflare": {"1.1.1.1", "cloudflare-dns.com"},
	"google":     {"8.8.8.8", "dns.google"},
	"quad9":      {"9.9.9.9", "dns.quad9.net"},
	"alidns":     {"223.5.5.5", "dns.alidns.com"},
	"dnspod":     {"119.29.29.29", "doh.pub"},
}

func readSettings(raw string) (settings, bool) {
	s := settings{MTU: 1500, IPv6: true, Final: "proxy", DNS: "cloudflare",
		ServiceMode: "tun", MixedPort: 12334, LanSharingPort: 12338, EnableMixedPort: true,
		TestURL: defaultProbeURL, TimeoutMs: 5000, DirectDNS: "alidns", DNSStrategy: "auto", DirectDNSStrategy: "auto",
		IntervalSec: 600, ToleranceMs: int(config.BalancerTolerance), Concurrency: 4, BestIndex: -1,
		AutoMode: "lowest", ChainStatus: config.ChainStatusOff, ChainMode: config.ChainModeProfile,
		TLSFragmentPackets: "tlshello", TLSFragmentSize: "10-30", TLSFragmentSleep: "2-8", TLSPaddingSize: "1-1500"}
	if raw != "" && (len(raw) > 20<<20 || json.Unmarshal([]byte(raw), &s) != nil) {
		return settings{}, false
	}
	if !s.validListeners() || !s.normalizeAuto() || !s.KeepTop.valid() || !s.validRegions() {
		return settings{}, false
	}
	switch s.CertificateStore {
	case "", "system", "chrome", "mozilla":
	default:
		return settings{}, false
	}
	switch s.TunImplementation {
	case "":
		s.TunImplementation = "gvisor"
	case "gvisor", "sing15", "mixed", "system":
	default:
		return settings{}, false
	}
	switch s.IPv6Mode {
	case "": // Before the three-way control: keep the original IPv6 flag.
	case "ipv4_only":
		s.IPv6 = false
	case "ipv6_only", "prefer_ipv6":
		s.IPv6Mode, s.IPv6 = "prefer_ipv6", true
	case "prefer_ipv4":
		s.IPv6 = true
	default:
		return settings{}, false
	}
	u, err := url.Parse(s.TestURL)
	if s.IPInfoURL != "" {
		ip, e := url.Parse(s.IPInfoURL)
		if e != nil || ip.Scheme != "https" || ip.User != nil || ip.Hostname() == "" || ip.Fragment != "" || len(s.IPInfoURL) > 2048 {
			return settings{}, false
		}
	}
	if err != nil || len(s.TestURL) > 2048 || (u.Scheme != "https" && !(s.ProfileTest && u.Scheme == "http")) ||
		u.Hostname() == "" || u.User != nil || u.Fragment != "" ||
		s.MTU < 1280 || s.MTU > 1500 || s.TimeoutMs < 1000 || s.TimeoutMs > 30000 ||
		s.IntervalSec < 30 || s.IntervalSec > 86400 || s.ToleranceMs < 0 || s.ToleranceMs > 10000 ||
		s.Concurrency < 1 || s.Concurrency > 16 || len(s.Rules) > 128 ||
		!transferSize(s.UploadBytes) || !transferSize(s.DownloadBytes) ||
		len(s.ChainContent) > 8<<20 || !s.validTLS() ||
		!validAction(s.Final) || !s.validRuleSets() || !validStrategy(s.DNSStrategy) || !validStrategy(s.DirectDNSStrategy) ||
		dnsServer(s.DNS, "remote") == nil || dnsServer(s.DirectDNS, "domestic") == nil {
		return settings{}, false
	}
	return s, true
}

func transferSize(n int) bool {
	return n == 0 || (n >= 1024 && n <= 128<<10 && n&(n-1) == 0)
}

func (s settings) validTLS() bool {
	switch s.TLSFragmentPackets {
	case "tlshello", "1-1", "1-2", "1-3", "1-4", "1-5":
	default:
		return false
	}
	return validRange(s.TLSFragmentSize, 1, 1500) && validRange(s.TLSFragmentSleep, 0, 500) && validRange(s.TLSPaddingSize, 1, 1500)
}

func validRange(value string, min, max uint64) bool {
	lower, upper, span := strings.Cut(value, "-")
	a, err := strconv.ParseUint(lower, 10, 16)
	if err != nil || a < min || a > max {
		return false
	}
	if !span {
		return true
	}
	b, err := strconv.ParseUint(upper, 10, 16)
	return err == nil && a <= b && b <= max
}

func validAction(action string) bool {
	return action == "proxy" || action == "direct" || action == "block"
}

func routeAction(rule fields, action string) fields {
	switch action {
	case "block":
		rule["action"] = "reject"
	case "direct":
		rule["action"], rule["outbound"] = "route", directTag
	case "direct_with_fragment":
		rule["action"], rule["outbound"] = "route", fragmentTag
	default:
		rule["action"], rule["outbound"] = "route", selectedTag
	}
	return rule
}

func (r routeRule) compile() (fields, bool) {
	rule := fields{}
	if len(r.PackageNames) > 0 {
		if !r.validOwnerRule() {
			return nil, false
		}
		names := make([]string, len(r.PackageNames))
		for i, name := range r.PackageNames {
			names[i] = ownerToken(name)
		}
		rule["inbound"], rule["package_name"] = "vpn", names
	}
	if (!validAction(r.Outbound) && r.Outbound != "direct_with_fragment") || len(r.Protocols) > len(sniffers) || len(r.RuleSets) > 21 {
		return nil, false
	}
	if len(r.Protocols) > 0 {
		for _, name := range r.Protocols {
			if !slices.Contains(sniffers, name) {
				return nil, false
			}
		}
		rule["protocol"] = r.Protocols
	}
	if len(r.DomainRegexes) > 0 {
		if !validPatterns(r.DomainRegexes) {
			return nil, false
		}
		rule["domain_regex"] = r.DomainRegexes
	}
	switch r.Network {
	case "tcp", "udp":
		rule["network"] = r.Network
	case "", "all":
	default:
		return nil, false
	}
	for key, values := range map[string][]string{
		"domain": r.Domains, "domain_suffix": r.DomainSuffixes, "domain_keyword": r.DomainKeywords,
	} {
		if len(values) > 256 {
			return nil, false
		}
		var normalized []string
		for _, raw := range values {
			name := strings.ToLower(strings.TrimSpace(raw))
			if key == "domain_suffix" {
				name = strings.TrimPrefix(strings.TrimPrefix(name, "*."), ".")
			}
			if key != "domain_keyword" {
				var err error
				name, err = idna.Lookup.ToASCII(strings.TrimSuffix(name, "."))
				if err != nil || strings.Contains(name, "..") || strings.HasPrefix(name, ".") {
					return nil, false
				}
			}
			if name == "" || len(name) > 253 || strings.ContainsAny(name, "/:@") ||
				strings.IndexFunc(name, unicode.IsSpace) >= 0 || strings.IndexFunc(name, unicode.IsControl) >= 0 {
				return nil, false
			}
			normalized = append(normalized, name)
		}
		if len(normalized) > 0 {
			rule[key] = normalized
		}
	}
	// A typo must never turn a conditional direct rule into a catch-all.
	if !addEndpoints(rule, "", r.IPCidrs, r.Ports) || !addEndpoints(rule, "source_", r.SourceIPCidrs, r.SourcePorts) || (len(rule) == 0 && len(r.RuleSets) == 0) {
		return nil, false
	}
	return routeAction(rule, r.Outbound), true
}

func addEndpoints(rule fields, key string, cidrs, specs []string) bool {
	if len(cidrs) > 256 || len(specs) > 256 {
		return false
	}
	if len(cidrs) > 0 {
		var prefixes []string
		for _, raw := range cidrs {
			raw = strings.TrimSpace(raw)
			if ip, err := netip.ParseAddr(raw); err == nil && ip.Zone() == "" {
				prefixes = append(prefixes, netip.PrefixFrom(ip, ip.BitLen()).String())
			} else if prefix, err := netip.ParsePrefix(raw); err == nil {
				prefixes = append(prefixes, prefix.Masked().String())
			} else {
				return false
			}
		}
		rule[key+"ip_cidr"] = prefixes
	}
	var ports []uint16
	var ranges []string
	for _, spec := range specs {
		a, b, span := strings.Cut(strings.TrimSpace(spec), ":")
		start, err := strconv.ParseUint(a, 10, 16)
		if err != nil || start == 0 {
			return false
		}
		if !span {
			ports = append(ports, uint16(start))
		} else {
			end, err := strconv.ParseUint(b, 10, 16)
			if err != nil || end < start {
				return false
			}
			ranges = append(ranges, a+":"+b)
		}
	}
	if len(ports) > 0 {
		rule[key+"port"] = ports
	}
	if len(ranges) > 0 {
		rule[key+"port_range"] = ranges
	}
	return true
}

func (s settings) validListeners() bool {
	if (s.ServiceMode != "tun" && s.ServiceMode != "proxy") || s.ServiceMode == "proxy" && s.KillSwitch ||
		s.MixedPort == 0 || s.LanSharingPort == 0 || s.MixedPort == s.LanSharingPort ||
		(s.LocalProxyAuth || s.AllowConnectionFromLAN) && strings.TrimSpace(s.LanSharingPassword) == "" ||
		len(s.LanSharingAllowedIPs) > 256 || len(s.LanSharingPassword) > 255 ||
		strings.IndexFunc(s.LanSharingPassword, unicode.IsControl) >= 0 ||
		(s.LanSharingPassword != "" && len([]rune(s.LanSharingPassword)) < 4) {
		return false
	}
	for _, ip := range s.LanSharingAllowedIPs {
		if _, err := netip.ParsePrefix(ip); err != nil {
			if addr, err := netip.ParseAddr(ip); err != nil || addr.Zone() != "" {
				return false
			}
		}
	}
	return true
}

func (s settings) mixedListeners() ([]option.Inbound, []option.Rule, error) {
	h := &config.HiddifyOptions{}
	h.EnableTun = s.ServiceMode != "proxy"
	h.MixedPort, h.EnableMixedPort = s.MixedPort, &s.EnableMixedPort
	h.LocalProxyAuth, h.LocalProxyInVpn = s.LocalProxyAuth, s.LocalProxyInVpn
	h.AllowConnectionFromLAN, h.LanSharingPort = s.AllowConnectionFromLAN, s.LanSharingPort
	h.ProxySecret, h.LanSharingAllowedIPs = s.LanSharingPassword, s.LanSharingAllowedIPs
	if h.AllowConnectionFromLAN && len(h.LanSharingAllowedIPs) == 0 {
		// A wildcard listener also receives cellular and globally routable IPv6
		// traffic. Require an explicit allowlist for non-private sources.
		h.LanSharingAllowedIPs = []string{"10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16",
			"169.254.0.0/16", "fc00::/7", "fe80::/10"}
	}
	return config.HarmonyMixed(h)
}

func (s settings) platformProfile(ctx context.Context, offline bool, dir string) (*option.Options, int) {
	owners := !offline && len(s.ownerPackages()) > 0
	if owners && (!ownerFinderAvailable() || s.ServiceMode != "tun" || s.Serverless) {
		return nil, badRequest
	}
	servers := []fields{dnsServer(s.DNS, "remote"), {"tag": "bootstrap", "type": "local"}}
	directResolver := "remote"
	if s.SplitDNS && !offline {
		directResolver = "domestic"
		servers = append(servers, dnsServer(s.DirectDNS, directResolver))
	}
	dns := fields{"servers": servers, "reverse_mapping": true, "final": "remote"}
	var rules []fields
	if owners {
		// A stale selected identity must never reach the shared DNS handler,
		// internal probe exemptions or any outbound. A miss is not stale.
		rules = append(rules, fields{"inbound": "vpn", "network": []string{"tcp", "udp"},
			"package_name": []string{ownerToken(ownerStale)}, "action": "reject"})
	}
	if !s.IPv6 {
		dns["strategy"] = "ipv4_only"
		rules = append(rules, fields{"ip_version": 6, "action": "reject", "method": "drop"})
	}
	if !offline && s.guardFakeRanges(dir) {
		// The router restores valid FakeIP destinations before matching.
		// No synthetic IP may fall through to LAN bypass or any outbound.
		rules = append(rules, fields{"ip_cidr": config.FakeIPRanges, "action": "reject"})
	}
	rules = append(rules, fields{"port": 53, "action": "hijack-dns"})
	var policy routingPolicy
	if !offline {
		if !policy.compile(ctx, s, dir, directResolver) {
			return nil, badRequest
		}
		dns["servers"], dns["rules"] = s.dnsPolicy(servers, policy.dns)
		if s.ResolveDestination && !s.useFakeDNS() {
			policy.resolveBeforeIP(s)
		}
		// Preset resolver destinations, including their IPv6 addresses, must
		// travel by proxy even when a later region rule would send them direct.
		var resolverMatch fields
		if address := s.groupAddress(true); s.DNSFallback && address != "" {
			if route, exists := config.HarmonyResolverRoute(address, selectedTag); exists {
				match := route.DefaultOptions
				protected := routeAction(fields{"domain": match.Domain, "ip_cidr": match.IPCIDR}, "proxy")
				if owners {
					resolverMatch = fields{"domain": match.Domain, "ip_cidr": match.IPCIDR}
				}
				policy.routes = append([]fields{protected}, policy.routes...)
			}
		}
		if s.BlockQuic {
			policy.rejectProxyQUIC(s.Final == "proxy")
		}
		if resolverMatch != nil {
			policy.protectOwnerResolvers(resolverMatch)
		}
		rules = append(rules, policy.sniffRules()...)
		rules = append(rules, policy.routes...)
	}
	var mixed []option.Inbound
	var guards []option.Rule
	if !offline {
		var err error
		mixed, guards, err = s.mixedListeners()
		if err != nil || s.ServiceMode == "proxy" && len(mixed) == 0 {
			return nil, badRequest
		}
		if s.Final != "proxy" {
			tags := []string{"vpn"}
			for _, in := range mixed {
				tags = append(tags, in.Tag)
			}
			rules = append(rules, routeAction(fields{"inbound": tags}, s.Final))
		}
		if owners {
			guardUnknownOwners(rules)
		}
	}
	// v6.2.1 always monitors selected nodes. Empty URLs restore a default
	// external probe. Reject that URL before any dial and schedule our own
	// explicit tests instead. Our loopback regression checks for extra dials.
	profile := fields{
		"log":          fields{"disabled": true},
		"experimental": fields{"monitoring": fields{"urls": []string{":disabled"}}},
		"dns":          dns,
		"route":        fields{"ipv6_fallback": s.IPv6, "rules": rules, "final": selectedTag},
	}
	if s.CertificateStore != "" {
		profile["certificate"] = fields{"store": s.CertificateStore}
	}
	if !offline && s.ServiceMode != "proxy" {
		stackName := s.TunImplementation
		if stackName == "sing15" {
			stackName = "go"
		}
		profile["inbounds"] = []fields{{"tag": "vpn", "type": "tun", "interface_name": "hdy0",
			"address": []string{"172.19.0.1/30", "fdfe:dcba:9876::1/64"},
			"mtu":     s.MTU, "stack": stackName, "strict_route": s.StrictRoute || s.KillSwitch,
			"auto_route": false, "dns_mode": "hijack", "dns_address": []string{"172.19.0.2"}}}
	} else if offline {
		profile["route"] = fields{"final": selectedTag}
	}
	encoded, err := json.Marshal(profile)
	if err != nil {
		return nil, buildFailed
	}
	cfg, err := config.ReadSingOptions(ctx, &config.ReadOptions{Content: string(encoded)})
	if err != nil {
		return nil, buildFailed
	}
	if s.DNSFallback {
		for i, server := range cfg.DNS.Servers {
			remote := server.Tag == "remote"
			if !remote && server.Tag != "domestic" {
				continue
			}
			if address := s.groupAddress(remote); address != "" {
				if err = config.HarmonyResolverGroup(cfg.DNS, i, address, selectedTag, remote); err != nil {
					return nil, buildFailed
				}
			}
		}
	}
	if !offline {
		cfg.Inbounds = append(cfg.Inbounds, mixed...)
		cfg.Route.Rules = append(guards, cfg.Route.Rules...)
		cfg.Route.RuleSet = policy.sets
		for _, tag := range []string{directTag, fragmentTag} {
			for _, rule := range rules {
				if rule["outbound"] != tag {
					continue
				}
				dialer := option.DialerOptions{DomainResolver: &option.DomainResolveOptions{
					Server: directResolver, Strategy: s.clientStrategy(directResolver)}}
				if tag == fragmentTag {
					dialer.TLSFragment = option.TLSFragmentOptions{Enabled: true, Size: s.TLSFragmentSize, Sleep: s.TLSFragmentSleep}
				}
				cfg.Outbounds = append(cfg.Outbounds, option.Outbound{Type: "direct", Tag: tag,
					Options: &option.DirectOutboundOptions{DialerOptions: dialer}})
				break
			}
		}
	}
	return cfg, ok
}
