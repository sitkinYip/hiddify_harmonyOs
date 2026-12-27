// Real provider configurations are only constructed and closed. There is
// deliberately no Start on one: an actual service may register a device or
// obtain server lists. Only the two local HTTP CONNECT relays are started.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"time"

	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/urltest"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/dns"
	"github.com/sagernet/sing-box/experimental/libbox"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/service"
	"github.com/sagernet/sing/service/filemanager"
)

func providerTests() error {
	target := httptest.NewTLSServer(http.HandlerFunc(testHTTP))
	defer target.Close()
	for _, mode := range []string{"warp_auto", "warp", "warp_awg", "warp_masque", "psiphon"} {
		for _, direction := range []string{"unblocker", "extra_security"} {
			if err := checkProvider(mode, direction, target.URL); err != nil {
				return fmt.Errorf("provider %s %s: %w", mode, direction, err)
			}
		}
	}
	fmt.Fprintln(output, "WARP and Psiphon configuration checks only, consent gates and simulated two-hop HTTPS in both directions passed")
	return nil
}

type stageFixture struct {
	adapter.Outbound
	stage adapter.Status
}

func (s stageFixture) Status() adapter.Status { return s.stage }

// Exercise the actual upstream option builder before replacing every service
// with a loopback proxy. This fixture never starts a WARP or Psiphon dialer.
func checkProviderFields(ctx context.Context, nodes []option.Outbound, s settings, dir string) error {
	body := `{"warp":{"license-key":"TEST_ONLY","endpoint":"profile","mtu":1340}}`
	if s.ChainMode == "psiphon" {
		body = `{"keepServer":true,"psiphon":{"protocol-mode":"cdn","osl-root-url":"https://lists.invalid/"}}`
		if !s.fixedProvider() {
			body = `{"keepServer":true,"psiphon":{"protocol-mode":"inproxy","conduit-pairing-id":"TEST_PAIR","beast-mode":true}}`
		}
	} else if !s.fixedProvider() {
		switch s.ChainMode {
		case "warp_auto":
			body = `{"warp":{"license-key":"TEST_ONLY","endpoint":"scan","mtu":1340,"scanner":{"search-noise":false,"count":4,"concurrency":1,"timeout":300},"masque":{"vhttp":"h2","udp-keepalive":19},"awg":{"jc":3,"jmin":2,"jmax":4}}}`
		case "warp_masque":
			body = `{"warp":{"license-key":"TEST_ONLY","endpoint":"profile","mtu":1340,"masque":{"vhttp":"h3","use-ipv6":true,"udp-timeout":12}}}`
		case "warp_awg":
			body = `{"warp":{"license-key":"TEST_ONLY","endpoint":"profile","mtu":1340,"awg":{"jc":1,"jmin":1,"jmax":3}}}`
		case "warp":
			body = `{"warp":{"license-key":"TEST_ONLY","endpoint":"custom","clean-ip":"warp.invalid","clean-port":2408,"mtu":1340,"noise":"2-3","noise-size":"32-64"}}`
		}
	}
	if err := json.Unmarshal([]byte(body), &s.Provider); err != nil {
		return err
	}
	plan, code := s.planChain(nodes, 0)
	if code != ok {
		return fmt.Errorf("configured plan %d", code)
	}
	cfg, code := buildProxy(ctx, nodes, s, plan, false, dir)
	if code != ok {
		return fmt.Errorf("configured build %d", code)
	}
	if s.ChainMode == "psiphon" {
		for _, out := range cfg.Outbounds {
			if out.Type != C.TypePsiphon {
				continue
			}
			p := out.Options.(*option.PsiphonOutboundOptions)
			if time.Duration(p.ServerAffinityGracePeriod) != 10*time.Second || p.EgressRegion != "DE" ||
				(s.fixedProvider() && (p.ProtocolMode != "cdn" || p.ObfuscatedServerListRootURL != "https://lists.invalid/")) ||
				(!s.fixedProvider() && (p.ProtocolMode != "inproxy" || p.InproxyPersonalCompartmentID != "TEST_PAIR" ||
					p.Scanner == nil || p.Scanner.SearchTimeout >= 0)) {
				return errors.New("Psiphon option mismatch")
			}
			return nil
		}
		return errors.New("missing Psiphon outbound")
	}
	if len(cfg.Endpoints) != 1 {
		return errors.New("missing WARP endpoint")
	}
	w := cfg.Endpoints[0].Options.(*option.WARPEndpointOptions)
	if w.Profile.License != "TEST_ONLY" || w.MTU != 1340 {
		return errors.New("WARP license or MTU mismatch")
	}
	if !s.fixedProvider() {
		switch s.ChainMode {
		case "warp_auto":
			if w.Scanner == nil || w.Scanner.SearchNoise || w.Scanner.Count != 4 || w.Scanner.Concurrency != 1 ||
				w.MASQUE == nil || w.MASQUE.VHTTP != "h2" || w.AWG == nil {
				return errors.New("auto protocol tuning lost")
			}
		case "warp_masque":
			if w.MASQUE == nil || w.MASQUE.VHTTP != "h3" || !w.MASQUE.UseIPv6 || time.Duration(w.UDPTimeout) != 12*time.Second {
				return errors.New("MASQUE settings lost")
			}
		case "warp_awg":
			if w.AWG == nil {
				return errors.New("AWG settings lost")
			}
		case "warp":
			if w.Server != "warp.invalid" || w.ServerPort != 2408 || w.Scanner != nil || !w.Noise.FakePacket.Enabled {
				return errors.New("custom endpoint settings lost")
			}
		}
	}
	return nil
}

type deepFixture struct {
	stageFixture
	calls int
}

func (d *deepFixture) DeepSearchAvailable() bool { return d.calls == 0 }
func (d *deepFixture) StartDeepSearch() error    { d.calls++; return nil }

func checkProvider(mode, direction, target string) error {
	exit, err := localProxy(strings.TrimPrefix(target, "https://"), 'Z', 0)
	if err != nil {
		return err
	}
	defer exit.Close()
	entry, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer entry.Close()
	var hits, secondHits atomic.Int32
	allowed := []string{exit.Addr().String(), strings.TrimPrefix(target, "https://")}
	go testHop(entry, allowed, &hits, 0)
	main, extra := entry, exit
	if direction == "unblocker" {
		main, extra = exit, entry
	}
	dir := os.TempDir()
	body := fmt.Sprintf(`{"outbounds":[{"type":"http","tag":"primary","server":"127.0.0.1","server_port":%d}]}`, main.Addr().(*net.TCPAddr).Port)
	if direction == "extra_security" {
		second, err := net.Listen("tcp4", "127.0.0.1:0")
		if err != nil {
			return err
		}
		defer second.Close()
		go testHop(second, allowed, &secondHits, 10*time.Millisecond)
		body = strings.TrimSuffix(body, "]}") + fmt.Sprintf(`,{"type":"http","tag":"second","server":"127.0.0.1","server_port":%d}]}`, second.Addr().(*net.TCPAddr).Port)
	}
	nodes, code := parseNodes(body)
	if code != ok {
		return errors.New("profile")
	}
	opts := fields{"chainStatus": direction, "chainMode": mode, "psiphonRegion": "DE", "testUrl": target + "/generate_204"}
	if direction == "extra_security" && mode == "psiphon" {
		opts["autoMode"], opts["balancerStrategy"] = config.DefaultProxySpread, "round-robin"
	}
	options := func() string { raw, _ := json.Marshal(opts); return string(raw) }
	s, valid := readSettings(options())
	if !valid {
		return errors.New("options")
	}
	if _, code := s.planChain(nodes, 0); code != consentRequired {
		return errors.New("missing consent accepted")
	}
	opts["chainConsent"] = "warp"
	if mode == "psiphon" {
		opts["chainConsent"] = "psiphon"
	}
	s, valid = readSettings(options())
	if !valid {
		return errors.New("settings")
	}
	invalid := s
	invalid.ChainConsent = "other"
	if _, code := invalid.planChain(nodes, 0); code != consentRequired {
		return errors.New("unrelated consent accepted")
	}
	if mode == "psiphon" {
		invalid = s
		invalid.PsiphonRegion = "DEU"
		if _, code := invalid.planChain(nodes, 0); code != badChain {
			return errors.New("malformed region accepted")
		}
	}
	if _, code := s.planChain(nodes, -1); code != ok {
		return errors.New("provider exit rejected automatic primary")
	}
	delete(opts, "chainConsent")
	for _, op := range []string{"test", "speed"} {
		q, _ := json.Marshal(request{Op: op, Index: -1, Dir: dir, Content: body, Settings: options()})
		if state := command(string(q)); state.Code != consentRequired || state.Testing {
			return errors.New("offline service probe accepted without consent")
		}
	}
	plan, code := s.planChain(nodes, 0)
	if code != ok {
		return fmt.Errorf("plan %d", code)
	}
	ctx, cancel := context.WithCancel(libbox.BaseContext(nil))
	ctx = filemanager.WithDefault(ctx, dir, dir, os.Getuid(), os.Getgid())
	session := &session{cancel: cancel, stats: &traffic{}}
	defer session.close()
	ctx = service.ContextWith[adapter.PlatformInterface](ctx, &platform{input: 1, output: 1, stats: session.stats})
	registry := service.FromContext[adapter.DNSTransportRegistry](ctx).(*dns.TransportRegistry)
	dns.RegisterTransport(registry, "local", newBootstrap)
	if err := checkProviderFields(ctx, nodes, s, dir); err != nil {
		return err
	}
	bad := s
	bad.Provider.Warp = &config.ChainWarpOptions{Endpoint: "scan", Scanner: &config.ChainWarpScannerOptions{CIDRs: []string{"127.0.0.0/8"}}}
	if _, code := bad.planChain(nodes, 0); code != badChain {
		return errors.New("non-provider range accepted")
	}
	cfg, code := buildProxy(ctx, nodes, s, plan, false, dir)
	if code != ok {
		return fmt.Errorf("build %d", code)
	}
	if err := libbox.CheckConfigOptions(cfg); err != nil {
		return fmt.Errorf("registry check: %w", err)
	}
	content, err := cfg.MarshalJSONContext(ctx)
	if err != nil {
		return err
	}
	cfg, err = config.ReadSingOptions(ctx, &config.ReadOptions{Content: string(content)})
	if err != nil {
		return err
	}
	if err = libbox.CheckConfigOptions(cfg); err != nil {
		return fmt.Errorf("round trip: %w", err)
	}
	if err = replaceProvider(s, cfg, extra, dir); err != nil {
		return err
	}
	// The helper has removed all endpoints and all provider types by now.
	if _, code = launchProxy(ctx, session, cfg, s, plan); code != ok {
		return fmt.Errorf("loopback launch %d", code)
	}
	active = session
	defer func() { active = nil }()
	session.nodes = newController(s, len(nodes))
	session.nodes.engine = session.proxies
	session.nodes.state.Active = 0
	if s.fixedProvider() {
		session.nodes.state.Selected = 0
	}
	original := session.proxies.provider
	if !s.fixedProvider() {
		retry := &deepFixture{stageFixture: stageFixture{original, adapter.StatusFailed}}
		session.proxies.provider = retry
		if !command(`{"op":"status"}`).DeepSearch || command(`{"op":"providerSearch"}`).Code != ok ||
			command(`{"op":"providerSearch"}`).Code == ok || retry.calls != 1 {
			return errors.New("provider retry availability")
		}
	}
	session.proxies.provider = stageFixture{original, adapter.StatusRegistering}
	session.nodes.run()
	if st := command(`{"op":"status"}`); st.Provider != "registering" || st.Testing || hits.Load() > 0 {
		return errors.New("probe before provider ready")
	}
	session.proxies.provider = original
	if st := command(`{"op":"status"}`); st.Provider != "ready" {
		return errors.New("wrong ready status")
	}
	terminal := adapter.Outbound(session.proxies.selector)
	if s.fixedProvider() {
		terminal = session.running.Instance().Box().Outbound().Default()
		if terminal.Tag() != selectedTag || session.proxies.selector.Tag() != chainMainTag {
			return errors.New("missing private primary selector")
		}
	} else {
		if st, err := awaitResults(); err != nil || st.Delays[0] <= 0 || hits.Load() == 0 {
			return errors.New("front failed to become usable")
		}
	}
	probeContext, end := context.WithTimeout(context.Background(), 3*time.Second)
	defer end()
	before := hits.Load()
	if _, err = urltest.URLTest(probeContext, s.TestURL, terminal); err != nil || hits.Load() <= before {
		return errors.New("selector skipped a hop")
	}
	if s.fixedProvider() {
		if switched := command(`{"op":"select","index":-1}`); switched.Code != ok {
			return fmt.Errorf("switch to auto %d", switched.Code)
		}
		st, err := awaitResults()
		if err != nil || st.Selected != -1 || len(st.Delays) != 2 || st.Delays[0] <= 0 || st.Delays[1] <= 0 ||
			st.Distributed != (mode == "psiphon") {
			return fmt.Errorf("provider primary auto %v %v %v", err, st.Delays, st.Distributed)
		}
		if switched := command(`{"op":"select","index":1}`); switched.Code != ok || switched.Selected != 1 {
			return fmt.Errorf("switch primary %d", switched.Code)
		}
		before := secondHits.Load()
		if _, err = urltest.URLTest(probeContext, s.TestURL, terminal); err != nil || secondHits.Load() <= before {
			return errors.New("provider ignored entry switch")
		}
		if state := command(`{"op":"rollback"}`); state.Code != ok || state.Selected != -1 {
			return errors.New("provider rollback did not restore automatic selection")
		}
		// Both primaries accept the destination directly. No single-hop
		// connection is allowed even if the exit itself is unavailable.
		exit.Close()
	} else {
		entry.Close()
	}
	if _, err = urltest.URLTest(probeContext, s.TestURL, terminal); err == nil {
		return errors.New("selector silently fell back")
	}
	return nil
}

// Validate and strip every non-HTTP transport before a service is started.
// Preserve only the detour and tag of the original WARP/Psiphon member.
func replaceProvider(s settings, cfg *option.Options, extra net.Listener, dir string) error {
	tag := s.providerTag()
	var detour string
	var kept []option.Outbound
	seen := 0
	for _, o := range cfg.Outbounds {
		switch o.Type {
		case C.TypeSelector, C.TypeHTTP, C.TypeBalancer:
			kept = append(kept, o)
		case C.TypeDirect:
			if o.Tag != config.OutboundDirectFragmentTag {
				return errors.New("unexpected direct")
			}
		case C.TypePsiphon:
			p := o.Options.(*option.PsiphonOutboundOptions)
			if o.Tag != tag || p.Scanner == nil || p.Scanner.Enabled == nil || *p.Scanner.Enabled || p.EgressRegion != "DE" || p.DataDirectory != filepath.Join(dir, "chain-psiphon") {
				return errors.New("psiphon provider settings")
			}
			if o.Lazy || cfg.Experimental.CacheFile == nil || cfg.Experimental.CacheFile.Path != filepath.Join(p.DataDirectory, "devices.db") {
				return errors.New("psiphon persistence settings")
			}
			detour = p.Detour
			seen++
		default:
			return errors.New("unexpected transport")
		}
	}
	for _, e := range cfg.Endpoints {
		if e.Tag != tag || e.Type != C.TypeWARP {
			return errors.New("unexpected endpoint")
		}
		w := e.Options.(*option.WARPEndpointOptions)
		modes := map[string]string{"warp": "wg", "warp_awg": "awg", "warp_auto": "auto", "warp_masque": "masque"}
		if e.Lazy || w.Mode != modes[s.ChainMode] || w.Scanner != nil || w.Server != "" || w.Profile.Detour != config.OutboundDirectFragmentTag || cfg.Experimental.CacheFile == nil ||
			!cfg.Experimental.CacheFile.Enabled || cfg.Experimental.CacheFile.Path != filepath.Join(dir, "chain-warp", "devices.db") {
			return errors.New("warp provider settings")
		}
		detour = w.Detour
		seen++
	}
	if seen != 1 || (s.fixedProvider() && detour != chainMainTag) || (!s.fixedProvider() && detour != "") {
		return errors.New("provider detour")
	}
	fixture := new(option.HTTPOutboundOptions)
	fixture.Server = "127.0.0.1"
	fixture.ServerPort = uint16(extra.Addr().(*net.TCPAddr).Port)
	fixture.Detour = detour
	cfg.Outbounds = append(kept, option.Outbound{Tag: tag, Type: C.TypeHTTP, Options: fixture})
	cfg.Endpoints = nil
	cfg.Experimental.CacheFile = nil
	return nil
}
