package main

import (
	"context"
	"os"
	"path/filepath"
	"strconv"

	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/hiddify/hiddify-core/v2/hcore"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/trafficcontrol"
	"github.com/sagernet/sing-box/dns"
	"github.com/sagernet/sing-box/experimental/libbox"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/protocol/group"
	"github.com/sagernet/sing/service"
	"github.com/sagernet/sing/service/filemanager"
)

const (
	selectedTag = config.OutboundSelectTag
	proxyPrefix = "hdy-node-"
	// Only an explicit proxy-mode start may omit the platform TUN.
	proxyOnlyFD = -2
)

// The relay buffer policy is process-global, not safe to toggle mid-copy.
// Configure it once, before creating either online or offline services.
func init() {
	info, _ := os.ReadFile("/proc/meminfo")
	if ram := physicalRAM(string(info)); ram > 0 {
		hcore.SetDeviceMemory(ram/4, smallDevice(ram))
	}
}

func nodeTag(i int) string { return proxyPrefix + strconv.Itoa(i) }

func validDir(dir string) bool {
	return filepath.IsAbs(dir) && filepath.Clean(dir) == dir && dir != "/"
}

func openProxy(fd int, content, node, dir string) (*session, int) {
	return openWithSettings(fd, content, node, dir, "")
}

func openWithSettings(fd int, content, node, dir, raw string) (*session, int) {
	if fd < 0 && fd != proxyOnlyFD {
		return nil, invalidDescriptor
	}
	if !validDir(dir) {
		return nil, badDirectory
	}
	// Only the VPN extension supplies this private sentinel as the options
	// argument. Never interpret subscription text as a command to enter guard.
	if raw == "#hdy-block-lan#" || raw == "#hdy-block#" {
		if fd < 0 {
			return nil, invalidDescriptor
		}
		return openBlocker(fd, raw == "#hdy-block-lan#")
	}
	options, valid := readSettings(raw)
	if !valid {
		return nil, badRequest
	}
	if (fd == proxyOnlyFD) != (options.ServiceMode == "proxy") {
		return nil, invalidDescriptor
	}
	nodes, code := parsePreferred(content, &options.preferred)
	if code != ok {
		return nil, code
	}
	selected := -1
	if node != autoTag {
		for i, out := range nodes {
			if node == out.Tag {
				selected = i
				break
			}
		}
		if selected < 0 {
			return nil, missingNode
		}
	}
	s, code := startProxy(fd, nodes, dir, options, selected)
	if code != ok {
		return nil, code
	}
	options.ChainContent = ""
	s.proxies.connections = newConnectionBook(nodes, options)
	s.proxies.observeUsage(s.running.Instance().TrafficManager())
	if fd == proxyOnlyFD && s.proxies.connections.manager != nil {
		s.stats.totals = s.proxies.connections.manager.Total
	}
	s.nodes = newController(options, len(nodes))
	s.nodes.state.Selected, s.nodes.state.Active = selected, s.proxies.initial
	s.nodes.engine = s.proxies
	s.nodes.healthTarget = &s.stats.health
	if options.PreferSameRegion || len(options.AutoRegions) > 0 {
		s.stats.regionHint = s.nodes.regionHint
	}
	for i, out := range s.proxies.out {
		if out == nil {
			s.nodes.state.Delays[i] = -1
		}
	}
	s.nodes.run()
	return s, ok
}

type proxySet struct {
	healthFlows *trafficcontrol.Manager
	journal     *logWriter
	manager     adapter.OutboundManager
	owner       *ownerBinding
	chain       *controller
	secondary   bool
	rulePools   map[string]*rulePool
	keep        *keepPlan
	connections connectionBook
	managed     []option.Outbound
	endpoints   []option.Endpoint
	logins      map[string]vpnHint
	dir         string
	initial     int
	preferred   int
	balance     *autoOutbound
	selector    *group.Selector
	out         []adapter.Outbound
	provider    adapter.Outbound
	router      adapter.Router
	dns         adapter.DNSRouter
}

// Offline workers never bind sockets, even with a proxy-mode settings copy.
func startProxy(fd int, nodes []option.Outbound, dir string, options settings, selected int) (*session, int) {
	offline := fd < 0 && fd != proxyOnlyFD
	if offline {
		// Offline tools may explicitly test any node. There is no default route.
		options.AutoRegions, options.PreferSameRegion = nil, false
		if options.usesProvider() {
			if code := options.validateProvider(); code != ok {
				return nil, code
			}
			if options.fixedProvider() {
				return nil, unsupportedMode
			}
		}
		selected = -1
	}
	plan, code := options.planChain(nodes, selected)
	if code != ok {
		return nil, code
	}
	if !offline {
		options.pools = options.makeRulePools(nodes, plan.blocked)
	}
	ctx, cancel := context.WithCancel(libbox.BaseContext(nil))
	s := &session{cancel: cancel, stats: &traffic{}}
	if !offline && options.MemoryLimit {
		s.resetBudget = limitRuntimeMemory()
	}
	defer func() {
		if s.proxies == nil {
			_ = s.close()
		}
	}()
	ctx = filemanager.WithDefault(ctx, dir, dir, os.Getuid(), os.Getgid())
	device := &platform{input: fd, output: fd, stats: s.stats, stackName: options.TunImplementation}
	var owner *ownerBinding
	if !offline && len(options.ownerPackages()) != 0 {
		owner = currentOwner.Load()
		if owner == nil || fd < 0 {
			return nil, badRequest
		}
	}
	ctx = service.ContextWith[adapter.PlatformInterface](ctx, device)
	ctx = service.ContextWith[adapter.DialObserver](ctx, s.stats)
	registry, valid := service.FromContext[adapter.DNSTransportRegistry](ctx).(*dns.TransportRegistry)
	if !valid {
		return nil, buildFailed
	}
	dns.RegisterTransport(registry, "local", newBootstrap)
	if !offline && options.useFakeDNS() {
		registerFakeDNS(registry, dir)
	}
	rulesCtx, releaseRules := context.WithCancel(ctx)
	s.releaseRules = releaseRules
	s.releaseTunnel = func() {
		if device.afterClose != nil {
			device.afterClose()
		}
	}
	cfg, code := buildProxy(rulesCtx, nodes, options, plan, offline, dir)
	if code != ok {
		return nil, code
	}
	if options.usesProvider() && !options.initProviderDirectory(dir) {
		return nil, badDirectory
	}
	if !offline {
		s.journal = startJournal(dir, cfg)
	}
	live, code := launchProxy(ctx, s, cfg, options, plan)
	if code == ok {
		if owner != nil && (owner != device.owner || owner != currentOwner.Load()) {
			_ = live.close()
			return nil, badRequest
		}
		live.proxies.owner = owner
		if device.afterStart != nil {
			device.afterStart()
		}
		live.proxies.endpoints = cfg.Endpoints
		live.proxies.logins = plan.logins
	}
	if code == ok && !offline {
		live.proxies.dir = dir
		for _, out := range cfg.Outbounds {
			if out.Tag != directTag && out.Tag != fragmentTag {
				live.proxies.managed = append(live.proxies.managed, out)
			}
		}
	}
	return live, code
}

func launchProxy(ctx context.Context, s *session, cfg *option.Options, options settings, plan chainPlan) (*session, int) {
	initial := plan.initial
	if (options.usesBalancer() || len(options.pools) > 0 || plan.group != nil) && !registerAuto(ctx) {
		return nil, buildFailed
	}
	// Use the upstream daemon lifecycle directly. The higher-level StartService
	// persists the last profile and installs an Android/Apple TUN wrapper.
	running, err := hcore.NewService(ctx, *cfg, nil)
	if err != nil {
		return nil, createFailed
	}
	s.running = running
	if running.Instance() == nil || running.Instance().Box() == nil {
		return nil, startFailed
	}
	instance := running.Instance().Box()
	if s.journal != nil {
		s.journal.attach(instance.LogFactory())
	}
	manager := instance.Outbound()
	target := nodeTag(initial)
	main := manager.Default()
	if (plan.group != nil || options.fixedProvider()) && options.ChainStatus == config.ChainStatusExtraSecurity {
		// In this direction the terminal route is the second selector. Its
		// members all dial through the private main selector, never direct.
		if main == nil || main.Tag() != selectedTag {
			return nil, badChain
		}
		main, _ = manager.Outbound(chainMainTag)
	}
	selector, valid := main.(*group.Selector)
	if !valid || !selector.SelectOutbound(target) || selector.Selected("tcp").Tag() != target {
		return nil, selectorFailed
	}
	resolver := service.FromContext[adapter.DNSRouter](running.Instance().Context())
	if resolver == nil {
		return nil, startFailed
	}
	p := &proxySet{initial: initial, preferred: plan.preferred, selector: selector, router: instance.Router(), dns: resolver, out: make([]adapter.Outbound, len(plan.blocked))}
	p.manager = manager
	p.healthFlows = running.Instance().TrafficManager()
	p.journal = s.journal
	p.keep = plan.keep
	p.rulePools = options.pools
	if group, found := manager.Outbound(balanceTag); found {
		var valid bool
		p.balance, valid = group.(*autoOutbound)
		if !valid {
			return nil, selectorFailed
		}
	}
	if options.usesProvider() {
		var found bool
		p.provider, found = manager.Outbound(options.providerTag())
		if !found || p.provider == nil {
			return nil, badChain
		}
	}
	for i := range plan.blocked {
		if plan.blocked[i] {
			continue
		}
		out, found := manager.Outbound(nodeTag(i))
		if !found {
			return nil, selectorFailed
		}
		p.out[i] = out
	}
	if options.fixedProvider() {
		exit, valid := manager.Default().(*group.Selector)
		if !valid || !exit.SelectOutbound(options.providerTag()) || exit.Selected("tcp") != p.provider {
			return nil, badChain
		}
	}
	for _, pool := range p.rulePools {
		if pool.options == nil {
			continue
		}
		out, found := manager.Outbound(pool.target)
		if !found {
			return nil, selectorFailed
		}
		g, valid := out.(*autoOutbound)
		if !valid {
			return nil, selectorFailed
		}
		pool.live = g
	}
	if plan.group != nil {
		if !plan.group.attach(manager, p, options) {
			return nil, badChain
		}
		if len(cfg.Inbounds) > 0 {
			p.chain.engine.healthFlows = p.healthFlows
			p.chain.healthTarget = &s.stats.health
		}
		p.chain.run()
	}
	s.proxies = p
	return s, ok
}

// Normalize all standalone nodes in one pass. Stable internal tags avoid
// collisions with group names and keep subscription metadata out of the box.
// Lazy members are created on use. One bad server cannot poison startup.
func buildProxy(ctx context.Context, nodes []option.Outbound, options settings, plan chainPlan, offline bool, dir string) (*option.Options, int) {
	cfg, code := options.platformProfile(ctx, offline, dir)
	if code != ok {
		return nil, code
	}
	outs, code := plan.build(ctx, nodes, options, cfg, dir)
	if code != ok {
		return nil, code
	}
	cfg.Outbounds = append(outs, cfg.Outbounds...)
	for _, pool := range options.pools {
		if pool.options != nil {
			cfg.Outbounds = append(cfg.Outbounds, option.Outbound{Type: "balancer", Tag: pool.target, Options: pool.options})
		}
	}
	return cfg, ok
}
