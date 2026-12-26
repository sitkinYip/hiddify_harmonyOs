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
	var hits atomic.Int32
	go entryProxy(entry, exit.Addr().String(), &hits)
	main, extra := entry, exit
	if direction == "unblocker" {
		main, extra = exit, entry
	}
	dir := os.TempDir()
	body := fmt.Sprintf(`{"outbounds":[{"type":"http","tag":"primary","server":"127.0.0.1","server_port":%d}]}`, main.Addr().(*net.TCPAddr).Port)
	nodes, code := parseNodes(body)
	if code != ok {
		return errors.New("profile")
	}
	opts := fields{"chainStatus": direction, "chainMode": mode, "psiphonRegion": "DE", "testUrl": target + "/generate_204"}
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
	if s.fixedProvider() {
		if _, code := s.planChain(nodes, -1); code != unsupportedMode {
			return errors.New("provider exit accepted automatic primary")
		}
	}
	for _, op := range []string{"test", "speed"} {
		q, _ := json.Marshal(request{Op: op, Index: -1, Dir: dir, Content: body, Settings: options()})
		if state := command(string(q)); state.Code != unsupportedMode || state.Testing {
			return errors.New("offline service probe accepted")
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
	session.nodes = newController(s, 1)
	session.nodes.engine = session.proxies
	session.nodes.state.Active = 0
	if s.fixedProvider() {
		session.nodes.state.Selected = 0
	}
	original := session.proxies.provider
	session.proxies.provider = stageFixture{original, adapter.StatusRegistering}
	session.nodes.run()
	if st := command(`{"op":"status"}`); st.Provider != "registering" || st.Testing || hits.Load() > 0 {
		return errors.New("probe before provider ready")
	}
	session.proxies.provider = original
	if st := command(`{"op":"status"}`); st.Provider != "ready" {
		return errors.New("wrong ready status")
	}
	if s.fixedProvider() {
		for _, op := range []string{"select", "test", "speed", "rollback"} {
			if st := command(fmt.Sprintf(`{"op":"%s","index":0}`, op)); st.Code != unsupportedMode {
				return errors.New("changed fixed route")
			}
		}
	} else {
		if st, err := awaitResults(); err != nil || st.Delays[0] <= 0 || hits.Load() == 0 {
			return errors.New("front failed to become usable")
		}
	}
	probeContext, end := context.WithTimeout(context.Background(), 3*time.Second)
	defer end()
	before := hits.Load()
	if _, err = urltest.URLTest(probeContext, s.TestURL, session.proxies.selector); err != nil || hits.Load() <= before {
		return errors.New("selector skipped a hop")
	}
	entry.Close()
	if _, err = urltest.URLTest(probeContext, s.TestURL, session.proxies.selector); err == nil {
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
		case C.TypeSelector, C.TypeHTTP:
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
	if seen != 1 || (s.fixedProvider() && detour != nodeTag(0)) || (!s.fixedProvider() && detour != "") {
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
