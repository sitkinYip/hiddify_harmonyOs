package main

import (
	"context"
	"encoding/base64"
	"strconv"
	"strings"
	"time"

	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/common/json/badoption"
)

// A label is for the picker. References use object identity, never a label
// after sanitization or filtering. Only reachable dependencies are built.
type profileVertex struct {
	row                    option.Outbound
	login                  *vpnHint
	members                []*profileVertex
	via, download, initial *profileVertex
	state                  uint8
	issue                  nodeStatus
}

func plainNode(n option.Outbound) option.Outbound {
	if v, ok := n.Options.(*profileVertex); ok {
		n.Options = v.row.Options
	}
	return n
}
func isEndpoint(n option.Outbound) bool {
	switch n.Type {
	case C.TypeWireGuard, C.TypeAwg, C.TypeOpenVPNClient, C.TypeSSTPClient:
		return true
	}
	return false
}

func vpnServer(n option.Outbound) option.ServerOptions {
	n = plainNode(n)
	switch opts := n.Options.(type) {
	case *option.OpenVPNClientEndpointOptions:
		if opts.Server == "" && len(opts.Servers) > 0 {
			return opts.Servers[0].ServerOptions
		}
	case *option.WireGuardEndpointOptions:
		if len(opts.Peers) == 1 {
			return option.ServerOptions{Server: opts.Peers[0].Address, ServerPort: opts.Peers[0].Port}
		}
	case *option.AwgEndpointOptions:
		if len(opts.Peers) == 1 {
			return option.ServerOptions{Server: opts.Peers[0].Address, ServerPort: opts.Peers[0].Port}
		}
	}
	if wrapper, ok := n.Options.(option.ServerOptionsWrapper); ok {
		return wrapper.TakeServerOptions()
	}
	return option.ServerOptions{}
}

func validWGKey(key string) bool {
	data, err := base64.StdEncoding.DecodeString(key)
	return err == nil && len(data) == 32
}

// Accept client endpoints only. No subscription-controlled file names,
// system interfaces, server sockets or external namespaces.
func endpointIssue(node option.Outbound) nodeStatus {
	switch o := node.Options.(type) {
	case *option.WireGuardEndpointOptions:
		if o.System || o.ListenPort != 0 || o.Workers < 0 || o.Workers > 64 || o.AWG.IsAvailble() {
			return unsupportedNode
		}
		if len(o.Address) == 0 || len(o.Peers) == 0 || !validWGKey(o.PrivateKey) {
			return malformedNode
		}
		for _, peer := range o.Peers {
			if !validWGKey(peer.PublicKey) || (peer.PreSharedKey != "" && !validWGKey(peer.PreSharedKey)) ||
				peer.Address == "" || peer.Port == 0 || len(peer.AllowedIPs) == 0 || (len(peer.Reserved) > 0 && len(peer.Reserved) != 3) {
				return malformedNode
			}
		}
	case *option.AwgEndpointOptions:
		if o.ListenPort != 0 || o.UseIntegratedTun {
			return unsupportedNode
		}
		if len(o.Address) == 0 || len(o.Peers) == 0 || !validWGKey(o.PrivateKey) {
			return malformedNode
		}
		for _, peer := range o.Peers {
			if !validWGKey(peer.PublicKey) || (peer.PresharedKey != "" && !validWGKey(peer.PresharedKey)) ||
				peer.Address == "" || peer.Port == 0 || len(peer.AllowedIPs) == 0 || (len(peer.Reserved) > 0 && len(peer.Reserved) != 3) {
				return malformedNode
			}
		}
	case *option.OpenVPNClientEndpointOptions:
		if o.System || o.StaticKeyPath != "" {
			return unsupportedNode
		}
		if tls := o.TLS; tls != nil && (tls.CertificatePath != "" || tls.ClientCertificatePath != "" ||
			tls.ClientKeyPath != "" || tls.CRLPath != "" || tls.ControlWrap != nil && tls.ControlWrap.KeyPath != "") {
			return unsupportedNode
		}
		if vpnServer(node).Server == "" {
			return malformedNode
		}
	case *option.SSTPClientEndpointOptions:
		if o.System {
			return unsupportedNode
		}
		if o.Server == "" {
			return malformedNode
		}
		if tls := o.EAPTLS; tls != nil && (tls.CertificatePath != "" || tls.ClientCertificatePath != "" || tls.ClientKeyPath != "") {
			return unsupportedNode
		}
	default:
		return unsupportedNode
	}
	return usableNode
}

func groupMembers(n option.Outbound) []string {
	switch o := n.Options.(type) {
	case *option.SelectorOutboundOptions:
		return o.Outbounds
	case *option.URLTestOutboundOptions:
		return o.Outbounds
	case *option.FallbackOutboundOptions:
		return o.Outbounds
	case *option.BalancerOutboundOptions:
		return o.Outbounds
	}
	return nil
}

func vpnGraph(cfg *option.Options) []*profileVertex {
	// A serverless profile deliberately uses the physical network. Do not
	// admit it as a fallback, member or detour in a proxy subscription.
	serverless := len(cfg.Endpoints) == 0
	for _, out := range cfg.Outbounds {
		switch out.Type {
		case C.TypeDirect, C.TypeBlock, C.TypeDNS:
		default:
			serverless = false
		}
	}
	all := make([]*profileVertex, 0, len(cfg.Outbounds)+len(cfg.Endpoints))
	byName := make(map[string]*profileVertex)
	complex := len(cfg.Endpoints) > 0
	add := func(row option.Outbound) {
		v := &profileVertex{row: row}
		if _, dup := byName[row.Tag]; dup {
			byName[row.Tag] = nil
		} else {
			byName[row.Tag] = v
		}
		all = append(all, v)
	}
	for _, row := range cfg.Outbounds {
		add(row)
	}
	for _, end := range cfg.Endpoints {
		add(option.Outbound(end))
	}
	// Resolve each vertex once. A missing or recursive detour cannot silently
	// become a direct dial. A group can keep its other usable proxies.
	var check func(*profileVertex, int) bool
	check = func(v *profileVertex, depth int) bool {
		if v == nil || v.state == 1 || depth > 32 {
			return false
		}
		if v.state == 2 {
			return v.issue == usableNode
		}
		v.state = 1
		defer func() { v.state = 2 }()
		v.issue = dependentNode
		n := v.row
		if n.Type == C.TypeDirect && !serverless {
			v.issue = helperNode
			return false
		}
		if members := groupMembers(n); members != nil {
			complex = true
			seen := make(map[*profileVertex]bool)
			for _, name := range members {
				child := byName[name]
				if name != "" && !seen[child] && check(child, depth+1) {
					seen[child] = true
					v.members = append(v.members, child)
				}
			}
			if len(v.members) == 0 {
				return false
			}
			if o, ok := n.Options.(*option.SelectorOutboundOptions); ok && o.Default != "" && seen[byName[o.Default]] {
				v.initial = byName[o.Default]
			}
			v.issue = usableNode
			return true
		}
		var detour string
		if d, ok := n.Options.(option.DialerOptionsWrapper); ok {
			detour = d.TakeDialerOptions().Detour
		}
		if issue := classifyOutbound(n, detour); issue != usableNode {
			v.issue = issue
			return false
		}
		if detour != "" {
			complex = true
			v.via = byName[detour]
			if !check(v.via, depth+1) {
				return false
			}
		}
		if t := nodeTransport(n); t != nil && t.XHTTPOptions.Download != nil && t.XHTTPOptions.Download.Detour != "" {
			complex = true
			v.download = byName[t.XHTTPOptions.Download.Detour]
			if !check(v.download, depth+1) {
				return false
			}
		}
		v.issue = usableNode
		return true
	}
	for _, v := range all {
		check(v, 0)
	}
	if complex {
		for i, v := range all {
			if v.issue == usableNode {
				row := v.row
				row.Options = v
				all[i] = &profileVertex{row: row}
			}
		}
	}
	return all
}

type expandedProfile struct {
	leaves   option.Options
	groups   []option.Outbound
	vertices map[string]*profileVertex
	helpers  []string
}

// Map every reachable edge to stable private tags. This deliberately does
// not import DNS, inbounds, services or routes from a subscription.
func expandNodes(ctx context.Context, nodes []option.Outbound, s settings) (*expandedProfile, bool) {
	return expandTaggedNodes(ctx, nodes, s, "hdy-graph-")
}

func expandTaggedNodes(ctx context.Context, nodes []option.Outbound, s settings, helperPrefix string) (*expandedProfile, bool) {
	e := &expandedProfile{vertices: map[string]*profileVertex{}}
	tags := map[*profileVertex]string{}
	for _, n := range nodes {
		if v, ok := n.Options.(*profileVertex); ok {
			tags[v] = n.Tag
		}
	}
	var visit func(*profileVertex) bool
	visit = func(v *profileVertex) bool {
		if v == nil {
			return true
		}
		tag := tags[v]
		if tag == "" {
			tag = helperPrefix + strconv.Itoa(len(e.helpers))
			tags[v] = tag
			e.helpers = append(e.helpers, tag)
		}
		if e.vertices[tag] != nil {
			return true
		}
		e.vertices[tag] = v
		for _, m := range v.members {
			if !visit(m) {
				return false
			}
		}
		if !visit(v.via) || !visit(v.download) {
			return false
		}
		n := v.row
		n.Tag = tag
		if len(v.members) > 0 {
			names := make([]string, 0, len(v.members))
			for _, m := range v.members {
				names = append(names, tags[m])
			}
			switch o := n.Options.(type) {
			case *option.SelectorOutboundOptions:
				n.Options = &option.SelectorOutboundOptions{Outbounds: names, Default: tags[v.initial]}
			case *option.URLTestOutboundOptions:
				// The test URL is chosen by the user, never by a remote subscription.
				n.Options = &option.URLTestOutboundOptions{Outbounds: names, URL: s.TestURL, Interval: badoption.Duration(time.Duration(s.IntervalSec) * time.Second), Tolerance: o.Tolerance, Mode: o.Mode}
			case *option.BalancerOutboundOptions:
				b := *o
				b.Outbounds = names
				b.InterruptExistConnections = false
				b.Pool = min(max(0, b.Pool), len(names))
				b.MaxRetry = min(max(0, b.MaxRetry), len(names))
				n.Options = &b
			case *option.FallbackOutboundOptions:
				n.Options = &option.FallbackOutboundOptions{Outbounds: names, BlacklistTimeout: o.BlacklistTimeout}
			}
			n.Lazy = false
			e.groups = append(e.groups, n)
			return true
		}
		// Core patches options in place. Clone graph leaves so a second build,
		// or the other half of a shared dependency, still sees original tags.
		if isEndpoint(n) {
			end := option.Endpoint(n)
			data, err := end.MarshalJSONContext(ctx)
			var copy option.Endpoint
			if err != nil || copy.UnmarshalJSONContext(ctx, data) != nil || copy.Type != n.Type {
				return false
			}
			n.Options = copy.Options
		} else {
			data, err := n.MarshalJSONContext(ctx)
			var copy option.Outbound
			if err != nil || copy.UnmarshalJSONContext(ctx, data) != nil || copy.Type != n.Type {
				return false
			}
			n.Options = copy.Options
		}
		if d, ok := n.Options.(option.DialerOptionsWrapper); ok {
			o := d.TakeDialerOptions()
			o.Detour = tags[v.via]
			d.ReplaceDialerOptions(o)
		}
		if v.download != nil {
			nodeTransport(n).XHTTPOptions.Download.Detour = tags[v.download]
		}
		n.Lazy = true
		addProfileNode(&e.leaves, n)
		return true
	}
	for _, n := range nodes {
		if v, ok := n.Options.(*profileVertex); ok {
			if !visit(v) {
				return nil, false
			}
		} else {
			addProfileNode(&e.leaves, n)
		}
	}
	return e, true
}

func addProfileNode(dst *option.Options, n option.Outbound) {
	if isEndpoint(n) {
		dst.Endpoints = append(dst.Endpoints, option.Endpoint(n))
	} else {
		dst.Outbounds = append(dst.Outbounds, n)
	}
}

func (e *expandedProfile) prepare(s settings, n *option.Outbound, expected, detour, tag string, extra bool) bool {
	vertex := e.vertices[n.Tag]
	if vertex == nil {
		return s.prepare(n, expected, detour, tag)
	}
	rename := func(target string) string {
		if extra && strings.HasPrefix(target, proxyPrefix) {
			return "hdy-entry-" + strings.TrimPrefix(target, proxyPrefix)
		}
		return target
	}
	if len(vertex.members) > 0 {
		for i, key := range groupMembers(*n) {
			groupMembers(*n)[i] = rename(key)
		}
		if o, ok := n.Options.(*option.SelectorOutboundOptions); ok {
			o.Default = rename(o.Default)
		}
		n.Tag = tag
		return true
	}
	if vertex.via != nil {
		d, ok := n.Options.(option.DialerOptionsWrapper)
		if !ok {
			return false
		}
		expected = d.TakeDialerOptions().Detour
		if vertex.via != e.vertices[expected] {
			return false
		}
		detour = rename(expected)
	}
	var separate string
	if vertex.download != nil {
		transport := nodeTransport(*n)
		if transport == nil || transport.XHTTPOptions.Download == nil {
			return false
		}
		download := transport.XHTTPOptions.Download
		if vertex.download != e.vertices[download.Detour] {
			return false
		}
		separate = rename(download.Detour)
		download.Detour = ""
	}
	if !s.prepare(n, expected, detour, tag) {
		return false
	}
	if separate != "" {
		nodeTransport(*n).XHTTPOptions.Download.Detour = separate
	}
	return true
}
