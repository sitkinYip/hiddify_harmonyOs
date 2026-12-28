package main

import (
	"context"
	"fmt"
	"net/netip"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/hiddify/hiddify-core/v2/hcore"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/hiddify/ipinfo"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/service"
)

// No subscription text, server host names, auth, error strings, redirect
// targets or response bodies cross the process boundary.
type nodeMeta struct {
	hopTested  bool
	Index      int          `json:"index"`
	Protocol   string       `json:"protocol"`
	Port       int          `json:"port"`
	Server     nodeAddress  `json:"server"`
	Exit       nodeAddress  `json:"exit"`
	Warning    string       `json:"warning"`
	Reason     string       `json:"reason,omitempty"`
	Upgrade    string       `json:"upgrade"`
	RemoveAt   int64        `json:"removeAt"`
	Failure    string       `json:"failure"`
	Hop        string       `json:"hop"`
	HopType    string       `json:"hopType"`
	DeepSearch bool         `json:"deepSearch,omitempty"`
	HopDelay   int          `json:"hopDelay"`
	Running    bool         `json:"running"`
	Services   []siteAnswer `json:"services"`
}

type nodeAddress struct {
	IP      string   `json:"ip"`
	Country string   `json:"country"`
	Region  string   `json:"region"`
	City    string   `json:"city"`
	Org     string   `json:"org"`
	ASN     string   `json:"asn"`
	Kinds   []string `json:"kinds,omitempty"`
	Risk    *int32   `json:"risk,omitempty"`
}

type siteAnswer struct {
	ID       string `json:"id"`
	Category int    `json:"category"`
	Status   int    `json:"status"`
	Region   string `json:"region"`
	Detail   string `json:"detail"`
	Reason   string `json:"reason,omitempty"`
}

func metadataFailure(err error) string {
	switch errorCode(err, false) {
	case 1:
		return "timeout"
	case 2:
		return "dns"
	case 3:
		return "tls"
	default:
		return "network"
	}
}

func locationField(input string) string {
	value := strings.Join(strings.Fields(input), " ")
	if len(value) > 120 || strings.ContainsAny(value, "/@?&=#%\\<>") ||
		strings.IndexFunc(value, func(r rune) bool { return unicode.IsControl(r) || unicode.In(r, unicode.Cf) }) >= 0 {
		return ""
	}
	return value
}

func countryField(value string) string {
	value = strings.ToUpper(strings.TrimSpace(value))
	if len(value) != 2 || value[0] < 'A' || value[0] > 'Z' || value[1] < 'A' || value[1] > 'Z' {
		return ""
	}
	return value
}

func exitInfo(reply *hcore.ServiceCheckAddress) nodeAddress {
	if reply == nil {
		return nodeAddress{}
	}
	ip, err := netip.ParseAddr(reply.Ip)
	if err != nil || ip.Zone() != "" {
		return nodeAddress{}
	}
	org := reply.Org
	if org == "" {
		org = reply.Isp
	}
	result := nodeAddress{IP: ip.Unmap().String(), Country: countryField(reply.CountryCode),
		Region: locationField(reply.Region), City: locationField(reply.City), Org: locationField(org), ASN: locationField(reply.Asn)}
	// Match ipTypeVerdict in v6.2.1. A country-only fallback cannot
	// distinguish residential from a network of unknown origin.
	if reply.Source == "ipquery.io" {
		for _, kind := range []struct {
			yes bool
			id  string
		}{{reply.Datacenter, "datacenter"}, {reply.Vpn, "vpn"}, {reply.Proxy, "proxy"}, {reply.Tor, "tor"}, {reply.Mobile, "mobile"}} {
			if kind.yes {
				result.Kinds = append(result.Kinds, kind.id)
			}
		}
		if len(result.Kinds) == 0 {
			result.Kinds = []string{"residential"}
		}
		if reply.RiskScore >= 0 && reply.RiskScore <= 100 {
			score := reply.RiskScore
			result.Risk = &score
		}
	}
	return result
}

// Never relay arbitrary response text, errors or redirect URLs.
func serviceReason(detail string) string {
	switch detail {
	case "originals only":
		return "originals"
	case "Google asks for a CAPTCHA", "Cloudflare asks the browser to prove it is a person", "Meta asks the browser to prove it is a person":
		return "challenge"
	case "editing blocked":
		return "editing"
	case "the Premium page offers no plan and gives no reason":
		return "no_plan"
	case "the page tells no region: the country of the address":
		return "by_address"
	case "not offered in this region", "not available", "unsupported country", "unavailable in this region":
		return "region"
	case "Netflix refuses the address":
		return "refused"
	case "licensed title did not answer":
		return "licensed"
	}
	return ""
}

func siteAnswers(report *hcore.ServiceCheckReport) []siteAnswer {
	answers := make([]siteAnswer, 0, len(report.Results))
	for _, item := range report.Results {
		answer := siteAnswer{ID: item.Id, Category: int(item.Category), Status: int(item.Status), Region: countryField(item.Region)}
		answer.Reason = serviceReason(item.Detail)
		var elapsed int64
		var httpCode int32
		for _, step := range item.Steps {
			elapsed += step.DurationMs
			httpCode = step.Code
		}
		if httpCode > 0 {
			answer.Detail = fmt.Sprintf("HTTP %d · %d ms", httpCode, elapsed)
		} else if elapsed > 0 {
			answer.Detail = fmt.Sprintf("%d ms", elapsed)
		}
		answers = append(answers, answer)
	}
	return answers
}

// One in-flight test, with compact immutable snapshots for the UI. No history
// in files or global state. Discard everything when this session goes away.
type inspectionState struct {
	mu         sync.Mutex
	cancel     context.CancelFunc
	generation uint64
	pinned     int
	running    bool
	entries    map[int]nodeMeta
}

func (s *inspectionState) cancelLocked() {
	if s.cancel != nil {
		s.cancel()
		s.cancel = nil
	}
	s.generation++
	if s.running {
		entry := s.entries[s.pinned]
		entry.Running = false
		for _, answer := range entry.Services {
			if answer.Status == 0 {
				entry.Services = []siteAnswer{}
				break
			}
		}
		s.entries[s.pinned] = entry
		s.running = false
	}
}

func (s *inspectionState) close() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.cancelLocked()
	s.entries = nil
}

func (s *inspectionState) update(gen uint64, meta nodeMeta) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.generation != gen || !s.running {
		return
	}
	s.entries[meta.Index] = meta
	if !meta.Running {
		s.running = false
		s.cancel()
		s.cancel = nil
	}
}

// Source options are kept only by the running engine or an offline parse.
// A protected profile never exposes its server address or port.
func describeNode(index int, row option.Outbound, hidden bool) (nodeMeta, string) {
	row = plainNode(row)
	meta := nodeMeta{Index: index, Protocol: row.Type, Hop: "off", Services: []siteAnswer{}}
	if meta.Reason = option.InsecureReason(row.Options); meta.Reason != "" {
		meta.Warning = "insecure"
	}
	if hidden {
		return meta, ""
	}
	endpoint := vpnServer(row)
	if endpoint.Server == "" {
		return meta, ""
	}
	meta.Port = int(endpoint.ServerPort)
	host := canonicalHost(endpoint.Server)
	if ip, err := netip.ParseAddr(host); err == nil && ip.Zone() == "" {
		meta.Server.IP = ip.Unmap().String()
	}
	return meta, host
}

type inspectionTarget struct {
	outbound  adapter.Outbound
	hop       adapter.Outbound
	endToEnd  bool
	dns       adapter.DNSRouter
	host      string
	testURL   string
	ipInfoURL string
	timeout   time.Duration
}

func checksExit(op string, sites []string) bool {
	return op == "locate" || (op == "services" && slices.Contains(sites, "ip_type"))
}

func (s *session) describeLive(index int, hidden bool) (nodeMeta, inspectionTarget) {
	c, p := s.nodes, s.proxies
	options := c.settings
	mainTag, hopTag := nodeTag(index), ""
	if options.ChainStatus == config.ChainStatusUnblocker {
		hopTag = pinnedTag
		if options.usesProvider() {
			hopTag = options.providerTag()
		}
	} else if options.ChainStatus == config.ChainStatusExtraSecurity {
		hopTag = mainTag
		if options.usesProvider() {
			hopTag = options.providerTag()
		} else {
			mainTag = "hdy-entry-" + strconv.Itoa(index)
		}
	}
	if p.chain != nil {
		mainTag = nodeTag(index)
		p.chain.mu.Lock()
		hopTag = chainMemberTag(p.chain.state.Active)
		p.chain.mu.Unlock()
	}
	var row option.Outbound
	var hopType string
	for _, candidate := range p.managed {
		if candidate.Tag == mainTag {
			row = candidate
		}
		if candidate.Tag == hopTag {
			hopType = candidate.Type
		}
	}
	meta, host := describeNode(index, row, hidden)
	target := inspectionTarget{outbound: p.out[index], dns: p.dns, host: host, testURL: options.TestURL,
		ipInfoURL: options.IPInfoURL,
		timeout:   time.Duration(options.TimeoutMs) * time.Millisecond}
	manager := s.running.Instance().Box().Outbound()
	if p.chain != nil && options.ChainStatus == config.ChainStatusExtraSecurity && target.outbound != nil {
		// Egress and service checks must use the live exit selector. The
		// main member alone is an entry, not a complete outbound path.
		target.outbound = p.chain.engine.selector
	} else if options.fixedProvider() && target.outbound != nil {
		// A shared exit cannot be measured through an inactive entry.
		if index != c.state.Active && index != c.state.Selected {
			target.outbound = nil
		} else {
			target.outbound = p.provider
		}
	}
	if hopTag != "" {
		// An extra-security exit is reachable only through the selected
		// member. Test that complete path and never bypass the final hop.
		target.endToEnd = options.ChainStatus == config.ChainStatusExtraSecurity
		if target.endToEnd {
			target.hop = target.outbound
		} else {
			target.hop, _ = manager.Outbound(hopTag)
		}
		meta.Hop, meta.HopType = "pending", hopType
		if options.usesProvider() {
			meta.HopType = options.ChainMode
			meta.DeepSearch = !options.fixedProvider() && p.canRetryProvider()
			switch p.providerStatus() {
			case "ready":
				meta.Hop = "ready"
			case "failed":
				meta.Hop = "failed"
			}
		} else if c.state.Delays[index] > 0 {
			meta.Hop = "ready"
		}
		if target.hop == nil {
			meta.Hop = "blocked"
		}
	}
	if target.outbound == nil {
		meta.Failure = "dependent"
		if meta.Hop != "off" {
			meta.Hop = "blocked"
		}
		return meta, target
	}
	if reason := adapter.InsecureReason(manager, mainTag); reason != "" {
		meta.Reason = reason
		meta.Warning = "insecure"
	}
	if changes := adapter.SunsetWarnings(manager, mainTag, time.Now()); len(changes) > 0 {
		meta.Upgrade, meta.RemoveAt = changes[0].ID, changes[0].RemoveAt.UnixMilli()
	}
	if err := adapter.StatusError(target.outbound); err != nil {
		meta.Failure = metadataFailure(err)
	} else if c.state.Delays[index] == -1 {
		meta.Failure = "network"
		if index < len(c.failures) && c.failures[index] != "" {
			meta.Failure = c.failures[index]
		}
	}
	return meta, target
}

// The secondary controller has its own indices, history and cancellation.
// An entry is not an exit. Never send a service or location check through
// an entry alone, even if its own latency probe succeeds.
func (s *session) describeSecondary(index int, hidden bool) (nodeMeta, inspectionTarget) {
	p := s.proxies
	var row option.Outbound
	tag := chainMemberTag(index)
	for _, candidate := range p.managed {
		if candidate.Tag == tag {
			row = candidate
			break
		}
	}
	meta, host := describeNode(index, row, hidden)
	options := s.nodes.settings
	target := inspectionTarget{host: host, dns: p.dns, testURL: options.TestURL, ipInfoURL: options.IPInfoURL,
		timeout: time.Duration(options.TimeoutMs) * time.Millisecond}
	if options.ChainStatus == config.ChainStatusExtraSecurity {
		target.outbound = p.chain.engine.out[index]
	}
	return meta, target
}

// Keep the session and selection stable while choosing an outbound. No DNS,
// network test, or user-supplied parse may run under the lifecycle lock.
func metadataCommand(q request) status {
	response := emptyStatus(0)
	if q.Content != "" {
		if q.Op != "metadata" || q.Index < 0 {
			return response.withCode(badRequest)
		}
		nodes, code := parseNodes(q.Content)
		if code != ok {
			return response.withCode(code)
		}
		if q.Index >= len(nodes) {
			return response.withCode(missingNode)
		}
		meta, _ := describeNode(q.Index, nodes[q.Index], q.Hidden)
		response.Meta = &meta
		return response
	}
	lifecycle.Lock()
	defer lifecycle.Unlock()
	s := active
	if s == nil || s.running == nil || s.nodes == nil || s.proxies == nil {
		return response.withCode(notConnected)
	}
	c, state := s.nodes, &s.inspection
	if q.Secondary {
		c, state = s.proxies.chain, &s.hopInspection
		if c == nil {
			return response.withCode(missingNode)
		}
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	state.mu.Lock()
	defer state.mu.Unlock()
	if c.closed {
		return response.withCode(notConnected)
	}
	c.inspection = state
	if q.Op == "inspectCancel" {
		if q.Index < 0 || q.Index == state.pinned {
			state.cancelLocked()
		}
		return response
	}
	index := q.Index
	if index == -1 {
		// A group is the concrete member in use when the user tapped the
		// check. Polling it must not follow subsequent rotation.
		if q.Op == "inspectStatus" && state.entries != nil {
			index = state.pinned
		} else {
			index = c.state.Active
			if !q.Secondary && c.state.Distributed && s.proxies.balance != nil {
				// The controller's scan reference is not an observed exit.
				index = -1
				if recent := s.proxies.balance.recent(); recent >= 0 && recent < len(c.state.Delays) && c.state.Delays[recent] != -1 {
					index = recent
				}
			}
		}
	}
	if index < 0 || index >= len(c.engine.out) || index >= len(c.state.Delays) {
		return response.withCode(missingNode)
	}
	var meta nodeMeta
	var target inspectionTarget
	if q.Secondary {
		meta, target = s.describeSecondary(index, q.Hidden)
	} else {
		meta, target = s.describeLive(index, q.Hidden)
	}
	if previous, exists := state.entries[index]; exists {
		meta.Running = previous.Running
		meta.Services = previous.Services
		meta.Exit = previous.Exit
		if q.Op != "locate" && !q.Hidden && previous.Server.IP != "" {
			meta.Server = previous.Server
		}
		if (q.Op == "metadata" || q.Op == "inspectStatus") && meta.Failure == "" {
			meta.Failure = previous.Failure
		}
		if previous.hopTested && meta.Hop != "off" && meta.Hop != "blocked" && meta.Hop != "failed" {
			meta.hopTested = true
			meta.Hop, meta.HopDelay = previous.Hop, previous.HopDelay
		}
	}
	response.Meta = &meta
	switch q.Op {
	case "metadata", "inspectStatus":
		return response
	case "services":
		q.Sites = hcore.HarmonyServiceSites(q.Sites)
		if len(q.Sites) == 0 {
			return response.withCode(badRequest)
		}
		meta.Services = []siteAnswer{}
	case "locate":
		q.Sites = []string{"ip_type"}
	case "hopTest":
		if target.hop == nil {
			return response.withCode(unsupportedMode)
		}
		meta.Hop, meta.HopDelay = "pending", 0
		meta.hopTested = false
	default:
		return response.withCode(badRequest)
	}
	if target.outbound == nil {
		return response.withCode(chainLoop)
	}
	if state.running {
		return response.withCode(busy)
	}
	if state.entries == nil {
		state.entries = make(map[int]nodeMeta)
	}
	if len(state.entries) >= 64 {
		// Bound history for large subscriptions. Never evict a running test.
		for key := range state.entries {
			if key != index {
				delete(state.entries, key)
				break
			}
		}
	}
	// A fresh IP check must never display a previous exit, even while the
	// new check is pending, cancelled or unable to reach the service.
	if checksExit(q.Op, q.Sites) {
		meta.Exit = nodeAddress{}
	}
	meta.Running = true
	state.generation++
	state.running = true
	state.pinned = index
	// Only inspection errors belong in the cache. describeLive reads the
	// current node health independently on each poll.
	job := meta
	job.Failure = ""
	state.entries[index] = job
	ctx, cancel := context.WithTimeout(s.running.Instance().Context(), 75*time.Second)
	state.cancel = cancel
	go func(gen uint64) {
		state.run(ctx, gen, q.Op, q.Sites, target, job)
		if checksExit(q.Op, q.Sites) {
			c.refreshInspectedRegion()
		}
	}(state.generation)
	return response
}

func (state *inspectionState) run(ctx context.Context, gen uint64, op string, sites []string, target inspectionTarget, meta nodeMeta) {
	defer func() {
		if recover() != nil || ctx.Err() != nil || meta.Failure == "network" {
			meta.Failure = "network"
			if checksExit(op, sites) {
				meta.Exit = nodeAddress{}
			}
			// Published slices are immutable, even on cancellation.
			meta.Services = append([]siteAnswer{}, meta.Services...)
			for i, item := range meta.Services {
				if item.Status == 0 {
					meta.Services[i].Status = 5
				}
			}
		}
		meta.Running = false
		state.update(gen, meta)
	}()
	if ctx.Err() != nil {
		return
	}
	if op == "hopTest" {
		release := adapter.AcquireOutbound(target.hop)
		defer release()
		test, cancel := context.WithTimeout(ctx, target.timeout)
		defer cancel()
		ms, err := checkOutbound(test, target.hop, target.testURL, target.timeout, false)
		meta.hopTested = true
		if err != nil || test.Err() != nil {
			meta.Hop, meta.HopDelay = "failed", -1
		} else if target.endToEnd {
			meta.Hop, meta.HopDelay = "ready", 0
		} else {
			meta.Hop, meta.HopDelay = "ready", max(1, int(ms))
		}
		return
	}
	release := adapter.AcquireOutbound(target.outbound)
	defer release()
	var measured nodeAddress
	// ipinfo-url is optional and scoped to the selected profile. Never send
	// a direct request or send the node's server address to this endpoint.
	if op == "locate" && target.ipInfoURL != "" {
		test, cancel := context.WithTimeout(ctx, target.timeout)
		info, _, lookupErr := ipinfo.NewCustomIpApiProvider(target.ipInfoURL).GetIPInfo(test, target.outbound)
		cancel()
		if lookupErr == nil && info != nil {
			ip, parseErr := netip.ParseAddr(info.IP)
			if parseErr == nil && ip.Zone() == "" && countryField(info.CountryCode) != "" {
				meta.Exit = nodeAddress{IP: ip.Unmap().String(), Country: countryField(info.CountryCode),
					Region: locationField(info.Region), City: locationField(info.City), Org: locationField(info.Org)}
				if info.ASN > 0 {
					meta.Exit.ASN = "AS" + strconv.Itoa(info.ASN)
				}
				if target.host != "" {
					meta.Server = target.lookupServer(ctx, meta.Exit)
				}
				return
			}
		}
	}
	err := hcore.HarmonyCheckServices(ctx, target.outbound, sites, func(report *hcore.ServiceCheckReport) error {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if info := exitInfo(report.Address); info.IP != "" {
			measured = info
			meta.Exit = info
		}
		if op == "services" {
			meta.Services = siteAnswers(report)
		}
		state.update(gen, meta)
		return nil
	})
	if err != nil {
		meta.Failure = "network"
		return
	}
	if op == "locate" {
		if measured.IP == "" {
			// An error on a later lookup must never show the previous IP
			// as a new reading, particularly on a roaming provider.
			meta.Exit = nodeAddress{}
			meta.Failure = "lookup"
			return
		}
		if target.host != "" {
			meta.Server = target.lookupServer(ctx, measured)
		}
	}
}

func publicServerIP(ip netip.Addr) bool {
	ip = ip.Unmap()
	if !ip.IsValid() || ip.Zone() != "" || !ip.IsGlobalUnicast() || ip.IsPrivate() {
		return false
	}
	// Also suppress carrier NAT, benchmarking, synthetic and documentation
	// addresses. They have no useful public geolocation.
	for _, entry := range []string{"0.0.0.0/8", "100.64.0.0/10", "192.0.0.0/24", "192.0.2.0/24", "198.18.0.0/15", "198.51.100.0/24", "203.0.113.0/24", "240.0.0.0/4", "2001:db8::/32", "2001:2::/48", "64:ff9b::/96"} {
		if netip.MustParsePrefix(entry).Contains(ip) {
			return false
		}
	}
	return true
}

func (target inspectionTarget) lookupServer(parent context.Context, exit nodeAddress) nodeAddress {
	ctx, cancel := context.WithTimeout(parent, 10*time.Second)
	defer cancel()
	ip, err := netip.ParseAddr(target.host)
	if err != nil {
		// Ask the existing server resolver, never the VPN's Fake DNS.
		manager := service.FromContext[adapter.DNSTransportManager](ctx)
		if target.dns == nil || manager == nil {
			return nodeAddress{}
		}
		resolver, exists := manager.Transport("bootstrap")
		if !exists {
			return nodeAddress{}
		}
		ips, err := target.dns.Lookup(ctx, target.host, adapter.DNSQueryOptions{Transport: resolver, DisableReverseMapping: true})
		if err != nil || len(ips) == 0 {
			return nodeAddress{}
		}
		ip = ips[0]
	}
	ip = ip.Unmap()
	if !ip.IsValid() || ip.Zone() != "" {
		return nodeAddress{}
	}
	server := nodeAddress{IP: ip.String()}
	if !publicServerIP(ip) {
		return server
	}
	if server.IP == exit.IP {
		return exit
	}
	// Use a single HTTPS provider from the core's server-IP list. Never
	// fall back to plaintext resolution or send a hostname or credential.
	provider := ipinfo.NewIpInfoIoProvider()
	provider.URL = "https://ipinfo.io/" + server.IP + "/json"
	if target.outbound == nil {
		return server
	}
	info, _, err := provider.GetIPInfo(ctx, target.outbound)
	if err != nil || info == nil {
		return server
	}
	resolved, err := netip.ParseAddr(info.IP)
	if err != nil || resolved.Unmap() != ip || countryField(info.CountryCode) == "" {
		return server
	}
	server.Country = countryField(info.CountryCode)
	server.City, server.Region = locationField(info.City), locationField(info.Region)
	server.Org = locationField(info.Org)
	if info.ASN > 0 {
		server.ASN = "AS" + strconv.Itoa(info.ASN)
	}
	return server
}
