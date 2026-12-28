package main

import (
	"context"
	"encoding/json"
	"reflect"
	"slices"
	"time"

	"github.com/hiddify/hiddify-core/v2/config"
	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/experimental/libbox"
	"github.com/sagernet/sing/service"
)

// The extension reuses its system TUN for changes sing-box cannot hot reload.
// Keep a positive list of reloadable fields. A new setting defaults to rebuild.
const rebuildRequired = 30

func coldOptions(s settings) settings {
	if s.KeepTop != nil {
		// Last measurements are session inputs, never a policy change.
		keep := *s.KeepTop
		keep.Delays = nil
		keep.Observed = nil
		s.KeepTop = &keep
	}
	s.BypassLAN, s.BlockAds, s.CNDirect, s.SplitDNS = false, false, false, false
	s.DNS, s.DirectDNS, s.DNSStrategy, s.DirectDNSStrategy = "", "", "", ""
	s.DNSFallback, s.ResolveDestination = false, false
	s.AdsRevision, s.CNRevision, s.Final = "", "", ""
	s.RouteRegion, s.LibraryRevisions = "", nil
	s.Rules, s.RuleSets, s.BestIndex, s.preferred = nil, nil, -1, ""
	s.RuleOrder, s.SystemDirect, s.pools = nil, false, nil
	s.BlockQuic = false
	s.ResumeRegion = false
	return s
}

// Called with lifecycle held. Reuse the exact selector and members (including
// the current manual selection). New routes apply only to new connections.
func reloadPolicy(raw string) int {
	if active == nil || active.running == nil || active.nodes == nil || active.proxies == nil {
		return notConnected
	}
	next, valid := readSettings(raw)
	if !valid || raw == "" {
		return badRequest
	}
	c, p := active.nodes, active.proxies
	c.mu.Lock()
	defer c.mu.Unlock()
	// The extension's UID snapshot and the router's owner cache both belong
	// to one VPN generation. The upstream search level can only increase.
	if !slices.Equal(next.ownerPackages(), c.settings.ownerPackages()) ||
		(p.owner != nil && p.owner != currentOwner.Load()) {
		return rebuildRequired
	}
	if next.usesProvider() || next.ChainContent != "" || next.useFakeDNS() != c.settings.useFakeDNS() ||
		next.bootstrapStrategy() != c.settings.bootstrapStrategy() ||
		!reflect.DeepEqual(next.ruleFilters(), c.settings.ruleFilters()) ||
		!reflect.DeepEqual(coldOptions(next), coldOptions(c.settings)) {
		return rebuildRequired
	}
	// Local binary matchers retain a file watcher after the reload request
	// returns. Only retire their snapshots once the next generation is live.
	rulesCtx, release := context.WithCancel(active.running.Instance().Context())
	defer func() {
		if release != nil {
			release()
		}
	}()
	next.pools = p.rulePools
	cfg, code := next.platformProfile(rulesCtx, false, p.dir)
	if code != ok {
		return code
	}
	cfg.Outbounds = append(p.managed[:len(p.managed):len(p.managed)], cfg.Outbounds...)
	cfg.Endpoints = p.endpoints
	// HotReload permits log level changes but rejects disabling a live logger.
	// Reuse the writer and its subscriptions, including a running trace.
	if active.journal != nil {
		configureJournal(active.journal.dir, cfg)
	}
	ctx, cancel := context.WithTimeout(rulesCtx, 12*time.Second)
	defer cancel()
	result, err := active.running.HotReload(ctx, cfg)
	if err != nil || !result.Inbounds.IsEmpty() || active.running.Instance().Box().Outbound().Default() != p.selector {
		return rebuildRequired
	}
	if active.releaseRules != nil {
		active.releaseRules()
	}
	active.releaseRules, release = release, nil
	p.dns.ClearCache()
	return ok
}

// During a fault no previous proxy, resolver, selector or user rule is used.
// Keep consuming packets so the TUN never queues traffic to replay on recovery.
// Local unicast destinations are literal IPs. Never resolve hostnames or forward
// the tunnel DNS address and stale synthetic addresses through a LAN exception.
func openBlocker(fd int, allowLAN bool) (*session, int) {
	rules := []fields{
		{"ip_cidr": []string{"172.19.0.0/30", "fdfe:dcba:9876::/64", "198.18.0.0/15", "fc00::/18"}, "action": "reject", "method": "drop"},
	}
	if allowLAN {
		rules = append(rules, fields{"ip_cidr": []string{
			"10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16",
			"224.0.0.0/4", "255.255.255.255/32", "fc00::/7", "fe80::/10", "ff00::/8",
		}, "action": "route", "outbound": "lan"})
	}
	rules = append(rules, fields{"action": "reject", "method": "drop"})
	raw, err := json.Marshal(fields{
		"log": fields{"disabled": true},
		// In this fork an empty list selects the default public probe.
		// The blocker must never originate a connectivity check via LAN.
		"experimental": fields{"monitoring": fields{"urls": []string{":disabled"}}},
		"inbounds": []fields{{"type": "tun", "tag": "vpn", "interface_name": "hdy0",
			"address": []string{"172.19.0.1/30", "fdfe:dcba:9876::1/64"},
			"mtu":     1500, "stack": "gvisor", "auto_route": false, "dns_mode": "disabled"}},
		"outbounds": []fields{{"type": "direct", "tag": "lan"}},
		"route":     fields{"rules": rules},
	})
	if err != nil {
		return nil, buildFailed
	}
	ctx, cancel := context.WithCancel(libbox.BaseContext(nil))
	s := &session{cancel: cancel, stats: &traffic{}}
	defer func() {
		if s.engine == nil {
			cancel()
		}
	}()
	ctx = service.ContextWith[adapter.PlatformInterface](ctx, &platform{input: fd, output: fd, stats: s.stats})
	cfg, err := config.ReadSingOptions(ctx, &config.ReadOptions{Content: string(raw)})
	if err != nil {
		return nil, buildFailed
	}
	instance, err := box.New(box.Options{Context: ctx, Options: *cfg})
	if err != nil {
		return nil, createFailed
	}
	if err = instance.Start(); err != nil {
		return nil, startFailed
	}
	s.engine = instance
	return s, ok
}
