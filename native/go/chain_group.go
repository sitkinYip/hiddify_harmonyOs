package main

import (
	"context"
	"errors"
	"strconv"
	"strings"

	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/protocol/group"
)

// Group profiles are kept independent of both the main manual selector and
// the main automatic strategy. Only the terminal selector is a route target.
const (
	chainMainTag      = "hdy-chain-main"
	chainSelectorTag  = "hdy-chain-group"
	chainBalanceTag   = "hdy-chain-lowest"
	chainMemberPrefix = "hdy-chain-node-"
)

type chainGroup struct {
	nodes             []option.Outbound
	members           []option.Outbound
	selected, initial int
	graph             *expandedProfile
	keep              *keepPlan
}

func chainMemberTag(index int) string { return chainMemberPrefix + strconv.Itoa(index) }

func (s settings) groupTag() string {
	if s.ChainStatus == config.ChainStatusExtraSecurity {
		return selectedTag
	}
	return chainSelectorTag
}

// Compare the entire dependency closure, including a hidden intermediate
// proxy. A shared server must never be its own entry or exit, even during
// parallel tests or a change of automatic winner.
type hopAddress struct {
	host string
	port uint16
}
type hopSet map[hopAddress]bool

func hopAddresses(node option.Outbound) hopSet {
	addresses := hopSet{}
	seen := map[*profileVertex]bool{}
	var walk func(option.Outbound)
	walk = func(n option.Outbound) {
		if v, ok := n.Options.(*profileVertex); ok {
			if seen[v] {
				return
			}
			seen[v] = true
			for _, child := range append([]*profileVertex{v.via, v.download}, v.members...) {
				if child != nil {
					walk(option.Outbound{Options: child})
				}
			}
			n = v.row
		}
		add := func(server string, port uint16) {
			if server != "" {
				addresses[hopAddress{canonicalHost(server), port}] = true
			}
		}
		server := vpnServer(n)
		add(server.Server, server.ServerPort)
		switch o := n.Options.(type) {
		case *option.WireGuardEndpointOptions:
			for _, peer := range o.Peers {
				add(peer.Address, peer.Port)
			}
		case *option.AwgEndpointOptions:
			for _, peer := range o.Peers {
				add(peer.Address, peer.Port)
			}
		case *option.MieruOutboundOptions:
			for _, binding := range o.PortBindings {
				add(o.Server, binding.Port)
			}
		case *option.OpenVPNClientEndpointOptions:
			for _, peer := range o.Servers {
				add(peer.Server, peer.ServerPort)
			}
		}
	}
	walk(node)
	return addresses
}
func (a hopSet) overlaps(b hopSet) bool {
	if len(b) < len(a) {
		a, b = b, a
	}
	for address := range a {
		if b[address] {
			return true
		}
	}
	return false
}
func (a hopSet) include(b hopSet) {
	for address := range b {
		a[address] = true
	}
}

// Retain original UI indices after excluding groups and cyclic members.
// If two profiles overlap, give the explicit main pick priority. Otherwise
// reserve a main candidate that still permits the requested second profile.
func (p *chainPlan) planGroup(s settings, main, source []option.Outbound, selected int) int {
	if s.MainProfileID == s.ChainProfileID || len(source) == 0 || len(main) == 0 {
		return badChain
	}
	if selected >= len(main) {
		return missingNode
	}
	g := &chainGroup{nodes: source, selected: -1, initial: -1}
	blocked := make([]bool, len(source))
	if s.ChainKeepTop != nil {
		s.ChainKeepTop.plan(source, blocked)
	}
	other := make([]hopSet, len(source))
	all := hopSet{}
	for i, n := range source {
		if blocked[i] || len(groupMembers(plainNode(n))) > 0 || n.Type == C.TypePsiphon {
			blocked[i] = true
			continue
		}
		other[i] = hopAddresses(n)
		if len(other[i]) == 0 {
			blocked[i] = true
			continue
		}
		all.include(other[i])
		if n.Tag == s.ChainNode {
			g.selected = i
		}
	}
	if len(all) == 0 || s.ChainNode != autoTag && g.selected < 0 {
		return badChain
	}
	var reserved hopSet
	if s.KeepTop != nil {
		s.KeepTop.plan(main, p.blocked)
	}
	first := -1
	regions := s.regionChoice(len(main))
	// Prefer nodes that do not restrict the second selector. With two copies
	// of the same subscription, keep one entry and all distinct exits.
	for i, n := range main {
		if p.blocked[i] || selected >= 0 && i != selected || selected < 0 && !regions.admits(i) {
			continue
		}
		addresses := hopAddresses(n)
		if g.selected >= 0 && addresses.overlaps(other[g.selected]) {
			continue
		}
		if first < 0 || i == s.BestIndex || !addresses.overlaps(all) {
			first = i
			reserved = addresses
		}
		if !addresses.overlaps(all) {
			break
		}
	}
	if first < 0 {
		if selected < 0 && len(s.AutoRegions) > 0 {
			return regionUnavailable
		}
		return chainLoop
	}
	occupied := hopSet{}
	for i, n := range source {
		if blocked[i] || reserved.overlaps(other[i]) {
			blocked[i] = true
			continue
		}
		occupied.include(other[i])
		n.Tag = chainMemberTag(i)
		n.Lazy = true
		g.members = append(g.members, n)
		if g.initial < 0 || g.selected == i {
			g.initial = i
		}
	}
	if g.initial < 0 {
		return chainLoop
	}
	for i, n := range main {
		if !p.blocked[i] && occupied.overlaps(hopAddresses(n)) {
			p.blocked[i] = true
		}
	}
	if s.ChainKeepTop != nil {
		g.keep = s.ChainKeepTop.plan(source, blocked)
		if g.selected < 0 {
			g.initial = g.keep.initial(g.initial)
		}
	} else {
		g.keep = &keepPlan{}
	}
	g.keep.excluded = blocked
	p.group = g
	return ok
}

// Give upstream chain_profile.go only the reachable, locally validated
// graph. The original profile's DNS, routes, services and filenames are
// never part of the child group, nor are its private UI labels.
func (g *chainGroup) content(ctx context.Context, s settings) (string, error) {
	graph, valid := expandTaggedNodes(ctx, g.members, s, "hdy-chain-helper-")
	if !valid || len(graph.groups) > 0 {
		return "", errors.New("unsupported chain graph")
	}
	g.graph = graph
	raw, err := graph.leaves.MarshalJSONContext(ctx)
	return string(raw), err
}

func (p chainPlan) buildGroup(s settings, cfg *option.Options, built map[string]option.Outbound, main *option.Outbound) ([]option.Outbound, int) {
	g := p.group
	groupTag := config.ChainHopTag(s.ChainStatus, config.ChainModeProfile)
	selector := built[groupTag]
	opts, valid := selector.Options.(*option.SelectorOutboundOptions)
	if !valid || selector.Type != C.TypeSelector {
		return nil, badChain
	}
	expected, detour := "", ""
	if s.ChainStatus == config.ChainStatusExtraSecurity {
		main.Tag = chainMainTag
		expected, detour = selectedTag, chainMainTag
	}
	opts.Default = chainMemberTag(g.initial)
	opts.Outbounds = nil
	opts.InterruptExistConnections = false
	for _, member := range g.members {
		opts.Outbounds = append(opts.Outbounds, member.Tag)
	}
	selector.Tag = s.groupTag()
	selector.Lazy = false
	result := []option.Outbound{selector}
	if len(g.members) > 1 {
		automatic := built[config.ChainHopTag(s.ChainStatus, "lowest")]
		autoOpts, valid := automatic.Options.(*option.BalancerOutboundOptions)
		if !valid || automatic.Type != C.TypeBalancer || autoOpts.Strategy != "lowest-delay" {
			return nil, badChain
		}
		autoOpts.Outbounds = append([]string(nil), opts.Outbounds...)
		autoOpts.InterruptExistConnections = false
		automatic.Tag, automatic.Lazy = chainBalanceTag, false
		result = append(result, automatic)
		opts.Outbounds = append(opts.Outbounds, chainBalanceTag)
	}
	// The builder renamed the graph's private tags. Verify and map internal
	// detours back, then apply identical dial/TLS constraints to both hops.
	add := func(tag string, kind string) bool {
		n := built[config.ChainProfileMemberTag(groupTag, tag)]
		if kind != n.Type || n.Options == nil {
			return false
		}
		n.Tag = tag
		v := g.graph.vertices[tag]
		if v != nil && v.via != nil {
			d, ok := n.Options.(option.DialerOptionsWrapper)
			if !ok {
				return false
			}
			o := d.TakeDialerOptions()
			original, _, _ := strings.Cut(o.Detour, " § ")
			if o.Detour != config.ChainProfileMemberTag(groupTag, original) || g.graph.vertices[original] != v.via {
				return false
			}
			o.Detour = original
			d.ReplaceDialerOptions(o)
		}
		if v != nil && v.download != nil {
			t := nodeTransport(n)
			if t == nil || t.XHTTPOptions.Download == nil {
				return false
			}
			original, _, _ := strings.Cut(t.XHTTPOptions.Download.Detour, " § ")
			if t.XHTTPOptions.Download.Detour != config.ChainProfileMemberTag(groupTag, original) || g.graph.vertices[original] != v.download {
				return false
			}
			t.XHTTPOptions.Download.Detour = original
		}
		if !g.graph.prepare(s, &n, expected, detour, tag, false) {
			return false
		}
		if isEndpoint(n) {
			p.bindLogin(n.Tag, s.ChainProfileID, v)
			addProfileNode(cfg, n)
		} else {
			result = append(result, n)
		}
		return true
	}
	for _, n := range g.graph.leaves.Outbounds {
		if !add(n.Tag, n.Type) {
			return nil, badChain
		}
	}
	for _, n := range g.graph.leaves.Endpoints {
		if !add(n.Tag, n.Type) {
			return nil, badChain
		}
	}
	return result, ok
}

func (g *chainGroup) attach(manager adapter.OutboundManager, p *proxySet, s settings) bool {
	raw, found := manager.Outbound(s.groupTag())
	selector, valid := raw.(*group.Selector)
	if !found || !valid || !selector.SelectOutbound(chainMemberTag(g.initial)) {
		return false
	}
	second := &proxySet{manager: manager, initial: g.initial, preferred: g.initial, secondary: true, selector: selector,
		journal: p.journal, keep: g.keep, router: p.router, dns: p.dns, out: make([]adapter.Outbound, len(g.nodes))}
	for i, blocked := range g.keep.excluded {
		if blocked {
			continue
		}
		out, ok := manager.Outbound(chainMemberTag(i))
		if !ok || out == nil {
			return false
		}
		second.out[i] = out
	}
	if len(g.members) > 1 {
		raw, ok := manager.Outbound(chainBalanceTag)
		second.balance, valid = raw.(*autoOutbound)
		if !ok || !valid {
			return false
		}
	}
	// Manual bandwidth requests require a plan. Never inherit implicit downloads from the primary group.
	opts := settings{TestURL: s.TestURL, TimeoutMs: s.TimeoutMs, IntervalSec: s.IntervalSec,
		Concurrency: s.Concurrency, ToleranceMs: int(config.BalancerTolerance),
		AutoMode: config.DefaultProxyLowest, ChainStatus: config.ChainStatusOff, KeepTop: s.ChainKeepTop}
	c := newController(opts, len(g.nodes))
	c.state.Selected, c.state.Active = g.selected, g.initial
	c.engine = second
	p.chain = c
	return true
}
