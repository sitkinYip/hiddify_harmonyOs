package main

import (
	"context"
	"net/netip"
	"strings"
	"sync"

	"github.com/hiddify/hiddify-core/v2/config"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
	"golang.org/x/net/idna"
)

const pinnedTag = "hdy-fixed"

// Hiddify v6 config.BuildConfig keeps its active detour in package globals.
// An offline scan being cancelled can overlap the next service's startup.
var buildMu sync.Mutex

type chainPlan struct {
	logins    map[string]vpnHint
	keep      *keepPlan
	initial   int
	preferred int
	blocked   []bool
	hop       option.Outbound
	group     *chainGroup
}

// Keep the profile and original endpoint key across private tag rewrites,
// including the per-entry copies of a fixed exit.
func (p chainPlan) bindLogin(tag, profile string, vertex *profileVertex) {
	if vertex != nil && vertex.login != nil {
		h := *vertex.login
		h.Profile = profile
		p.logins[tag] = h
	}
}

func (s settings) planChain(nodes []option.Outbound, selected int) (chainPlan, int) {
	plan := chainPlan{initial: selected, preferred: -1, blocked: make([]bool, len(nodes))}
	plan.logins = make(map[string]vpnHint)
	for _, row := range nodes {
		if (row.Type == C.TypeDirect) != s.Serverless ||
			(s.Serverless && (s.KillSwitch || s.ChainStatus != config.ChainStatusOff)) {
			return plan, badChain
		}
	}
	if s.ChainGroup && (s.ChainStatus == config.ChainStatusOff || s.ChainMode != config.ChainModeProfile || !s.ChainKeepTop.valid()) {
		return plan, badChain
	}
	switch s.ChainStatus {
	case config.ChainStatusOff:
	case config.ChainStatusExtraSecurity, config.ChainStatusUnblocker:
		if s.usesProvider() {
			if code := s.validateProvider(); code != ok {
				return plan, code
			}
			break
		}
		if s.ChainProfileID == "" || s.MainProfileID == "" || s.ChainNode == "" || (!s.ChainGroup && s.ChainNode == autoTag) {
			return plan, badChain
		}
		source := nodes
		if s.ChainProfileID != s.MainProfileID {
			var code int
			source, code = parseNodes(s.ChainContent)
			if code != ok {
				return plan, badChain
			}
			for _, row := range source {
				if row.Type == C.TypeDirect {
					return plan, badChain
				}
			}
		}
		if s.ChainGroup {
			if code := plan.planGroup(s, nodes, source, selected); code != ok {
				return plan, code
			}
			break
		}
		for _, node := range source {
			if node.Tag == s.ChainNode {
				plan.hop = node
				break
			}
		}
		if plan.hop.Options == nil {
			return plan, badChain
		}
		plan.hop.Tag = pinnedTag
		for i, node := range nodes {
			plan.blocked[i] = sameServer(node, plan.hop)
		}
	default:
		return plan, badChain
	}
	if selected >= len(nodes) {
		return plan, missingNode
	}
	if s.KeepTop != nil {
		plan.keep = s.KeepTop.plan(nodes, plan.blocked)
		if selected >= 0 && plan.keep.excluded[selected] {
			return plan, missingNode
		}
	}
	if selected >= 0 && plan.blocked[selected] {
		return plan, chainLoop
	}
	regions := s.regionChoice(len(nodes))
	for i, node := range nodes {
		if !plan.blocked[i] && regions.admits(i) && (len(s.AutoRegions) == 0 || plan.keep == nil || plan.keep.eligible(i)) &&
			(plan.preferred < 0 || s.preferFirst() && node.Tag == s.preferred) {
			plan.preferred = i
		}
	}
	if plan.keep != nil {
		plan.preferred = plan.keep.initial(plan.preferred)
	}
	if selected < 0 {
		if plan.preferred < 0 && regions != nil && regions.allowed != nil {
			return plan, regionUnavailable
		}
		plan.initial = plan.preferred
		if (!s.preferFirst() || s.PreferSameRegion && s.ResumeRegion && s.AutoMode != config.DefaultProxyFirst) &&
			s.BestIndex >= 0 && s.BestIndex < len(nodes) && regions.admits(s.BestIndex) && !plan.blocked[s.BestIndex] &&
			(plan.keep == nil || plan.keep.eligible(s.BestIndex)) {
			plan.initial = s.BestIndex
		}
	}
	if plan.initial < 0 {
		return plan, chainLoop
	}
	return plan, ok
}

// Compare canonical endpoint addresses, not labels. Two differently named
// entries on the same host and port must not become each other's next hop.
func sameServer(a, b option.Outbound) bool {
	left := vpnServer(a)
	right := vpnServer(b)
	if left.Server == "" || right.Server == "" {
		return false
	}
	return left.ServerPort == right.ServerPort && canonicalHost(left.Server) == canonicalHost(right.Server)
}
func canonicalHost(name string) string {
	name = strings.TrimSuffix(strings.TrimSpace(name), ".")
	if ip, err := netip.ParseAddr(strings.Trim(name, "[]")); err == nil {
		return ip.Unmap().String()
	}
	if ascii, err := idna.Lookup.ToASCII(name); err == nil {
		name = ascii
	}
	return strings.ToLower(name)
}

func (p chainPlan) normalize(ctx context.Context, nodes *option.Options, s settings) (*option.Options, int) {
	h := proxyOptions()
	h.DefaultProxy = s.AutoMode
	h.BalancerStrategy = s.BalancerStrategy
	h.TLSTricks.EnableFragment = s.TLSFragment
	h.TLSTricks.FragmentSize = s.TLSFragmentSize
	h.TLSTricks.FragmentSleep = s.TLSFragmentSleep
	h.TLSTricks.MixedSNICase = s.TLSMixedSNICase
	hop := config.ChainHopOptions{Mode: s.ChainMode}
	h.PsiphonKeepServer = s.Provider.KeepServer
	if s.usesProvider() {
		hop = s.providerHop()
	} else if p.group != nil {
		content, err := p.group.content(ctx, s)
		if err != nil {
			return nil, badChain
		}
		hop.Profile.Content = content
	} else if p.hop.Options != nil {
		// Pass only the explicitly pinned member to Hiddify's profile-hop builder.
		// Never send a profile path, a subscription URL, or user routing rules.
		profile := &option.Options{}
		if v, ok := p.hop.Options.(*profileVertex); ok && (len(v.members) > 0 || v.via != nil || v.download != nil) {
			return nil, badChain
		}
		addProfileNode(profile, plainNode(p.hop))
		content, err := profile.MarshalJSONContext(ctx)
		if err != nil {
			return nil, badChain
		}
		hop.Profile.Content = string(content)
	}
	if s.ChainStatus != config.ChainStatusOff {
		h.ChainStatus = s.ChainStatus
		if s.ChainStatus == config.ChainStatusExtraSecurity {
			h.ExtraSecurity = hop
		} else {
			h.Unblocker = hop
		}
	}
	buildMu.Lock()
	defer buildMu.Unlock()
	built, err := config.ParseBuildConfig(ctx, h, &config.ReadOptions{Options: nodes})
	if err != nil || built == nil {
		if s.ChainStatus != config.ChainStatusOff {
			return nil, badChain
		}
		return nil, buildFailed
	}
	return built, ok
}

// Only the complete two-hop members appear in the final selector. This also
// makes URL, bandwidth and health tests use exactly the route they measure.
// A fixed exit needs its own detour per candidate: sharing its upstream
// selector would test the active node even when measuring another member.
func (p chainPlan) build(ctx context.Context, nodes []option.Outbound, s settings, cfg *option.Options, dir string) ([]option.Outbound, int) {
	input := make([]option.Outbound, 0, len(nodes))
	tags := make([]string, 0, len(nodes))
	for i, out := range nodes {
		if p.blocked[i] {
			continue
		}
		out.Tag = nodeTag(i)
		out.Lazy = true
		input = append(input, out)
		tags = append(tags, out.Tag)
	}
	graph, valid := expandNodes(ctx, input, s)
	if !valid {
		return nil, buildFailed
	}
	built, code := p.normalize(ctx, &graph.leaves, s)
	if code != ok {
		return nil, code
	}
	normalized := make(map[string]option.Outbound, len(built.Outbounds))
	for _, out := range built.Outbounds {
		normalized[out.Tag] = out
	}
	for _, out := range graph.groups {
		normalized[out.Tag] = out
	}
	for _, end := range built.Endpoints {
		normalized[end.Tag] = option.Outbound(end)
	}
	selected := normalized[selectedTag]
	if selected.Type != C.TypeSelector {
		return nil, buildFailed
	}
	selection := &option.SelectorOutboundOptions{Outbounds: tags, Default: nodeTag(p.initial), InterruptExistConnections: false}
	selected.Options = selection
	selected.Lazy = false
	result := []option.Outbound{selected}
	if len(tags) > 1 && s.usesBalancer() {
		// The builder supplies the strategy, pool size and thresholds; only the
		// complete, verified chains in the manual selector are eligible here.
		group := normalized[config.OutboundRoundRobinTag]
		options, valid := group.Options.(*option.BalancerOutboundOptions)
		if !valid && len(graph.groups) > 0 {
			// A group and its only member may share one underlying transport.
			options = &option.BalancerOutboundOptions{Strategy: s.BalancerStrategy}
			group = option.Outbound{Type: C.TypeBalancer, Options: options}
			valid = true
		}
		if !valid || group.Type != C.TypeBalancer {
			return nil, buildFailed
		}
		options.Outbounds = append([]string(nil), tags...)
		if s.preferFirst() {
			firstTag(options.Outbounds, nodeTag(p.preferred))
		}
		options.InterruptExistConnections = false
		group.Tag, group.Lazy = balanceTag, false
		result = append(result, group)
		selection.Outbounds = append(selection.Outbounds, balanceTag)
	}
	if len(s.AutoRegions) > 0 && !s.Serverless {
		selection.Outbounds = append(selection.Outbounds, regionBlockTag)
		result = append(result, option.Outbound{Tag: regionBlockTag, Type: C.TypeBlock, Options: &option.StubOptions{}})
	}
	var hopJSON []byte
	var expected, detour string
	hopVertex, _ := p.hop.Options.(*profileVertex)
	if s.usesProvider() {
		provider, code := s.providerOptions(built, normalized, cfg, selection, dir)
		if code != ok {
			return nil, code
		}
		result = append(result, provider)
		if s.fixedProvider() {
			// DNS, routing, local proxy and health always terminate at the
			// provider. Only the provider can reach this private selector.
			result[0].Tag = chainMainTag
			result = append(result, option.Outbound{Type: C.TypeSelector, Tag: selectedTag,
				Options: &option.SelectorOutboundOptions{Outbounds: []string{s.providerTag()}, Default: s.providerTag()}})
		} else {
			expected, detour = s.providerTag(), s.providerTag()
		}
	} else if p.group != nil {
		second, code := p.buildGroup(s, cfg, normalized, &result[0])
		if code != ok {
			return nil, code
		}
		result = append(result, second...)
		if s.ChainStatus == config.ChainStatusUnblocker {
			expected, detour = config.ChainHopTag(s.ChainStatus, config.ChainModeProfile), chainSelectorTag
		}
	} else if p.hop.Options != nil {
		group := config.ChainHopTag(s.ChainStatus, config.ChainModeProfile)
		tag := config.ChainProfileMemberTag(group, pinnedTag)
		hop := normalized[tag]
		if hop.Type != p.hop.Type {
			return nil, badChain
		}
		if s.ChainStatus == config.ChainStatusUnblocker {
			if !s.prepare(&hop, "", "", pinnedTag) {
				return nil, badChain
			}
			if isEndpoint(hop) {
				p.bindLogin(hop.Tag, s.ChainProfileID, hopVertex)
				addProfileNode(cfg, hop)
			} else {
				result = append(result, hop)
			}
			expected, detour = group, pinnedTag
		} else {
			var err error
			hopJSON, err = hop.MarshalJSONContext(ctx)
			if err != nil {
				return nil, badChain
			}
			// Bound expansion of embedded certificates across a large profile.
			if len(hopJSON)*len(tags) > 32<<20 {
				return nil, tooLarge
			}
		}
	}
	for i, tag := range append(tags[:len(tags):len(tags)], graph.helpers...) {
		out := normalized[tag]
		if out.Options == nil || i < len(tags) && out.Type != input[i].Type {
			return nil, buildFailed
		}
		mainTag := tag
		if hopJSON != nil && i < len(tags) {
			mainTag = "hdy-entry-" + strings.TrimPrefix(tag, proxyPrefix)
		}
		if !graph.prepare(s, &out, expected, detour, mainTag, hopJSON != nil) {
			return nil, buildFailed
		}
		if isEndpoint(out) {
			p.bindLogin(out.Tag, s.MainProfileID, graph.vertices[tag])
			addProfileNode(cfg, out)
		} else {
			result = append(result, out)
		}
		if hopJSON != nil && i < len(tags) {
			var exit option.Outbound
			var err error
			if isEndpoint(p.hop) {
				var end option.Endpoint
				err = end.UnmarshalJSONContext(ctx, hopJSON)
				exit = option.Outbound(end)
			} else {
				err = exit.UnmarshalJSONContext(ctx, hopJSON)
			}
			if err != nil || exit.Type != p.hop.Type ||
				!s.prepare(&exit, selectedTag, mainTag, tag) {
				return nil, badChain
			}
			if isEndpoint(exit) {
				p.bindLogin(exit.Tag, s.ChainProfileID, hopVertex)
				addProfileNode(cfg, exit)
			} else {
				result = append(result, exit)
			}
		}
	}
	return result, ok
}

func (s settings) prepare(out *option.Outbound, expected, detour, tag string) bool {
	dialer, valid := out.Options.(option.DialerOptionsWrapper)
	if !valid || !supportedDetour(*out, expected) {
		return false
	}
	d := dialer.TakeDialerOptions()
	d.BindInterface = ""
	d.RoutingMark = 0
	d.Inet4BindAddress = nil
	d.Inet6BindAddress = nil
	d.NetworkStrategy = nil
	d.NetworkType = nil
	d.FallbackNetworkType = nil
	d.DomainResolver = &option.DomainResolveOptions{Server: "bootstrap", Strategy: s.bootstrapStrategy()}
	d.Detour = detour
	if detour != "" && s.ChainStatus == config.ChainStatusExtraSecurity {
		// In this order the upstream hop passes the exit's hostname to
		// the selected entry instead of resolving it on the local network.
		d.DomainResolver = nil
	}
	if transport := nodeTransport(*out); transport != nil {
		if download := transport.XHTTPOptions.Download; download != nil {
			// A separately routed XHTTP download must never bypass the entry.
			if download.Detour != "" && download.Detour != expected {
				return false
			}
			if detour != "" {
				download.Detour = detour
			}
		}
		s.completeTLS(*out, transport, &d)
	}
	dialer.ReplaceDialerOptions(d)
	out.Tag = tag
	out.Lazy = true
	return true
}

func nodeTransport(out option.Outbound) *option.V2RayTransportOptions {
	switch o := out.Options.(type) {
	case *option.VLESSOutboundOptions:
		return o.Transport
	case *option.VMessOutboundOptions:
		return o.Transport
	case *option.TrojanOutboundOptions:
		return o.Transport
	}
	return nil
}

// v6.2.1 config/outbound.go sets fragmentation and mixed case on applicable
// transports. Fill in the extra settings supported by its sing-box fork.
// Do not change trust anchors, insecure, server name or the uTLS fingerprint.
func (s settings) completeTLS(out option.Outbound, transport *option.V2RayTransportOptions, d *option.DialerOptions) {
	switch transport.Type {
	case C.V2RayTransportTypeWebsocket, C.V2RayTransportTypeGRPC, C.V2RayTransportTypeHTTPUpgrade, C.V2RayTransportTypeXHTTP, C.V2RayTransportTypeHTTP:
	default:
		return
	}
	wrapper, ok := out.Options.(option.OutboundTLSOptionsWrapper)
	if !ok {
		return
	}
	tls := wrapper.TakeOutboundTLSOptions()
	if tls == nil || !tls.Enabled || (tls.Reality != nil && tls.Reality.Enabled) {
		return
	}
	if s.TLSFragment && d.TLSFragment.Enabled && s.TLSFragmentPackets != "tlshello" {
		d.TLSFragment.Method = "range"
		d.TLSFragment.Range = s.TLSFragmentPackets
	}
	if s.TLSPadding && tls.UTLS != nil && tls.UTLS.Enabled {
		if tls.TLSTricks == nil {
			tls.TLSTricks = &option.TLSTricksOptions{}
		}
		tls.TLSTricks.PaddingMode = "random"
		tls.TLSTricks.PaddingSize = s.TLSPaddingSize
		wrapper.ReplaceOutboundTLSOptions(tls)
	}
}
