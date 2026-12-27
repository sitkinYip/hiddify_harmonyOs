package main

import (
	"context"
	"fmt"
	"net"
	"net/netip"
	"net/url"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"unicode"

	"github.com/hiddify/hiddify-core/v2/hcore"
	"github.com/sagernet/sing-box/common/trafficcontrol"
	"golang.org/x/net/idna"
)

// Only the route decision is returned. In particular no request URL, user
// info, process name, raw error or configuration is echoed to the page.
type routeResult struct {
	Destination string   `json:"destination"`
	Inbound     string   `json:"inbound"`
	Addresses   []string `json:"addresses"`
	DNSFailure  string   `json:"dnsFailure"`
	DNSRules    []string `json:"dnsRules"`
	Servers     []string `json:"servers"`
	Rule        string   `json:"rule"`
	Chain       []string `json:"chain"`
	Rejection   string   `json:"rejection"`
	Hijack      bool     `json:"hijack"`
}

var probePackage = regexp.MustCompile(`^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z0-9_]+)+$`)
var probingRoute = make(chan struct{}, 1)

// Keep the upstream scheme/explicit-port precedence. Normalize Unicode
// hostnames before DNS and reject invalid ports before they can become 443.
func routeRequest(q request) *hcore.RouteTestRequest {
	process := strings.TrimSpace(q.Process)
	network := strings.ToLower(q.Network)
	text := strings.TrimSpace(q.Target)
	if len(process) > 128 || (process != "" && !probePackage.MatchString(process)) ||
		(network != "" && network != "tcp" && network != "udp") || q.Port < 0 || q.Port > 65535 ||
		text == "" || len(text) > 4096 || strings.IndexFunc(text, unicode.IsControl) >= 0 {
		return nil
	}
	host, port := text, q.Port
	var rawPort string
	if strings.Contains(text, "://") {
		parsed, err := url.Parse(text)
		if err != nil || parsed.User != nil || parsed.Hostname() == "" || strings.HasSuffix(parsed.Host, ":") {
			return nil
		}
		host, rawPort = parsed.Hostname(), parsed.Port()
		if port == 0 && (parsed.Scheme == "http" || parsed.Scheme == "ws") {
			port = 80
		}
	} else if h, p, err := net.SplitHostPort(text); err == nil {
		if p == "" {
			return nil
		}
		host, rawPort = h, p
	} else if strings.HasPrefix(text, "[") && strings.HasSuffix(text, "]") {
		host = text[1 : len(text)-1]
	}
	if rawPort != "" {
		n, err := strconv.ParseUint(rawPort, 10, 16)
		if err != nil || n == 0 {
			return nil
		}
		port = int(n)
	}
	if ip, err := netip.ParseAddr(host); err == nil {
		if ip.Zone() != "" {
			return nil
		}
		host = ip.Unmap().String()
	} else {
		plain, err := idna.Lookup.ToASCII(strings.TrimSuffix(host, "."))
		if err != nil || plain == "" || len(plain) > 253 || strings.HasPrefix(plain, ".") || strings.Contains(plain, "..") {
			return nil
		}
		host = plain
	}
	return &hcore.RouteTestRequest{Target: host, Process: ownerToken(process), Port: uint32(port), Network: network}
}

func routeLabel(index int32, rule, action string) string {
	rule = displayRule(rule)
	value := fmt.Sprintf("[%d] %s => %s", index, rule, action)
	if strings.Contains(value, "://") || strings.ContainsAny(value, "@?#") ||
		strings.IndexFunc(value, func(r rune) bool { return unicode.IsControl(r) || unicode.In(r, unicode.Cf) }) >= 0 {
		return fmt.Sprintf("[%d]", index)
	}
	if len(value) > 768 {
		return strings.ToValidUTF8(value[:768], "") + "…"
	}
	return value
}

func routeError(reason string) string {
	switch text := strings.ToLower(reason); {
	case text == "":
		return ""
	case strings.Contains(text, "deadline"), strings.Contains(text, "timeout"):
		return "timeout"
	case strings.Contains(text, "nxdomain"), strings.Contains(text, "name error"):
		return "nxdomain"
	case strings.Contains(text, "no address"):
		return "empty"
	case strings.Contains(text, "drop"):
		return "drop"
	case strings.Contains(text, "reject"), strings.Contains(text, "reset"):
		return "reject"
	case strings.Contains(text, "not supported"):
		return "network"
	case strings.Contains(text, "outbound not found"):
		return "outbound"
	default:
		return "failed"
	}
}

func projectRoute(p *proxySet, report *hcore.RouteTestResponse) *routeResult {
	r := &routeResult{
		Destination: report.Destination, Inbound: report.Inbound,
		Addresses: []string{}, DNSRules: []string{}, Servers: []string{}, Chain: []string{},
		DNSFailure: routeError(report.DnsError), Rejection: routeError(report.Error),
		Hijack: strings.HasPrefix(report.Action, "hijack-dns"),
	}
	if report.RuleIndex >= 0 {
		r.Rule = routeLabel(report.RuleIndex, report.Rule, report.Action)
	}
	for _, addr := range report.Addresses {
		if ip, err := netip.ParseAddr(addr); err == nil && ip.Zone() == "" {
			r.Addresses = append(r.Addresses, ip.String())
		}
		if len(r.Addresses) == 128 {
			break
		}
	}
	for _, rule := range report.DnsRules {
		r.DNSRules = append(r.DNSRules, routeLabel(rule.Index, rule.Rule, rule.Action))
		if len(r.DNSRules) == 32 {
			break
		}
	}
	for _, server := range report.DnsServers {
		if tag, kind := connectionHost(server.Tag), connectionHost(server.Type); tag != "" && kind != "" {
			r.Servers = append(r.Servers, tag+" ("+kind+")")
		}
		if len(r.Servers) == 16 {
			break
		}
	}
	if r.Hijack || r.Rejection != "" {
		return r
	}
	// ProbeRoute returns device-to-exit order. flowChain expects the
	// reverse order saved in the tracker, then expands fixed detours.
	// Per-flow balancing is decided only when an actual socket is opened.
	tags := slices.Clone(report.Chain)
	if len(tags) == 0 && report.Outbound != "" {
		tags = []string{report.Outbound}
	}
	slices.Reverse(tags)
	r.Chain = p.flowChain(&trafficcontrol.TrackerMetadata{Chain: tags})
	if len(r.Chain) == 0 {
		r.Rejection = "outbound"
	} else if r.Chain[len(r.Chain)-1] == "auto" {
		if p.connections.before != "" {
			r.Chain = slices.Insert(r.Chain, len(r.Chain)-1, p.connections.before)
		}
		if p.connections.after != "" {
			r.Chain = append(r.Chain, p.connections.after)
		}
	}
	return r
}

func routeCommand(q request) status {
	result := emptyStatus(0)
	req := routeRequest(q)
	if req == nil {
		return result.withCode(badRequest)
	}
	select {
	case probingRoute <- struct{}{}:
		defer func() { <-probingRoute }()
	default:
		return result.withCode(busy)
	}
	lifecycle.Lock()
	s := active
	lifecycle.Unlock()
	if s == nil || s.running == nil || s.proxies == nil {
		return result.withCode(notConnected)
	}
	// Never hold the lifecycle lock while DNS is in flight. hcore takes
	// the running context and its own bounded timeout from this instance.
	answer := hcore.HarmonyTestRoute(context.Background(), s.running, req)
	lifecycle.Lock()
	defer lifecycle.Unlock()
	if active != s || answer == nil || answer.Destination == "" {
		return result.withCode(cancelled)
	}
	result.Route = projectRoute(s.proxies, answer)
	return result
}
