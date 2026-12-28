// Read and verify both CONNECT requests, then terminate TLS entirely on
// loopback. Closing the entry must make the selected route unusable even
// while the exit proxy is still listening.
package main

import (
	"bufio"
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"slices"
	"strings"
	"sync/atomic"
	"time"

	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/sagernet/sing-box/common/urltest"
	"github.com/sagernet/sing-box/experimental/libbox"
	"github.com/sagernet/sing-box/option"
)

func chainTests() error {
	target := httptest.NewTLSServer(http.HandlerFunc(testHTTP))
	defer target.Close()
	for _, mode := range []string{config.ChainStatusExtraSecurity, config.ChainStatusUnblocker} {
		if err := checkChainGroup(mode, target.URL); err != nil {
			return fmt.Errorf("chain group %s: %w", mode, err)
		}
		for _, shared := range []bool{false, true} {
			if err := checkChain(mode, shared, target.URL); err != nil {
				return fmt.Errorf("chain %s shared=%t: %w", mode, shared, err)
			}
		}
	}
	fmt.Fprintln(output, "Independent chain selectors: both directions, fastest, isolated transfers, manual, rollback, dead hop, missing profile and alias cycle passed")
	fmt.Fprintln(output, "Two-hop HTTPS for both orders and subscription layouts, cycle exclusion and fail-closed routing passed")
	return checkTLSSettings()
}

func entryProxy(ln net.Listener, exit string, hits *atomic.Int32) {
	testHop(ln, []string{exit}, hits, 0)
}

func testHop(ln net.Listener, allowed []string, hits *atomic.Int32, delay time.Duration) {
	for {
		c, err := ln.Accept()
		if err != nil {
			return
		}
		go func() {
			defer c.Close()
			c.SetDeadline(time.Now().Add(4 * time.Second))
			buffered := bufio.NewReader(c)
			req, err := http.ReadRequest(buffered)
			if err != nil || req.Method != "CONNECT" || !slices.Contains(allowed, req.Host) {
				return
			}
			time.Sleep(delay)
			next, err := net.DialTimeout("tcp4", req.Host, time.Second)
			if err != nil {
				return
			}
			defer next.Close()
			next.SetDeadline(time.Now().Add(4 * time.Second))
			hits.Add(1)
			fmt.Fprint(c, "HTTP/1.1 200 OK\r\n\r\n")
			go func() {
				_, _ = io.Copy(next, buffered)
				_ = next.(*net.TCPConn).CloseWrite()
			}()
			_, _ = io.Copy(c, next)
		}()
	}
}

func checkChainGroup(mode, target string) error {
	host := strings.TrimPrefix(target, "https://")
	var listeners [4]net.Listener
	var hits [4]atomic.Int32
	for i := range listeners {
		ln, err := net.Listen("tcp4", "127.0.0.1:0")
		if err != nil {
			return err
		}
		defer ln.Close()
		listeners[i] = ln
	}
	for i, ln := range listeners {
		allowed := []string{host}
		if mode == config.ChainStatusUnblocker && i > 0 {
			allowed = append(allowed, listeners[0].Addr().String())
		}
		if mode == config.ChainStatusExtraSecurity && i == 0 {
			for _, exit := range listeners[1:] {
				allowed = append(allowed, exit.Addr().String())
			}
		}
		if i == 3 {
			allowed = nil
		}
		var wait time.Duration
		if i == 1 {
			wait = 170 * time.Millisecond
		}
		go testHop(ln, allowed, &hits[i], wait)
	}
	member := func(i int, tag string) fields {
		return fields{"type": "http", "tag": tag, "server": "127.0.0.1", "server_port": listeners[i].Addr().(*net.TCPAddr).Port}
	}
	body := func(nodes ...fields) string { raw, _ := json.Marshal(fields{"outbounds": nodes}); return string(raw) }
	main := body(member(0, "primary"))
	other := body(member(0, "alias"), member(1, "slow"), member(2, "fast"), member(3, "dead"))
	options := fields{"chainStatus": mode, "chainMode": "profile", "chainGroup": true, "chainNode": autoTag, "chainProfileId": "other", "mainProfileId": "main", "testUrl": target + "/generate_204", "timeoutMs": 1800}
	start := func() (*session, int) {
		raw, _ := json.Marshal(options)
		return openWithSettings(1, main, "primary", os.TempDir(), string(raw))
	}
	for _, bad := range []string{"", "invalid", body(member(0, "alias"))} {
		options["chainContent"] = bad
		if s, code := start(); s != nil || code != badChain && code != chainLoop {
			return fmt.Errorf("accepted missing/cyclic profile %d", code)
		}
	}
	// With the same servers in both profiles, reserve a non-conflicting
	// pair. There is only one possible member under this Keep Top policy.
	main = body(member(0, "primary"), member(2, "fast"))
	options["chainContent"] = other
	options["chainKeepTop"] = fields{"count": 0, "tags": []string{"fast"}}
	options["chainNode"] = "fast"
	single, code := start()
	if code != ok {
		return fmt.Errorf("manual group %d", code)
	}
	manual := single.proxies.chain.execute(request{Op: "status", Index: -1})
	if manual.Selected != 2 || manual.Active != 2 || !slices.Equal(manual.Excluded, []int{0, 1, 3}) || single.proxies.out[1] != nil {
		single.close()
		return fmt.Errorf("overlapping profile [%d,%d], exclusions %v", manual.Selected, manual.Active, manual.Excluded)
	}
	single.close()
	delete(options, "chainKeepTop")
	main = body(member(0, "primary"))
	// A member whose hidden dependency already uses the primary server
	// would create a cycle even though its own address differs.
	dependent := member(2, "fast")
	dependent["detour"] = "§hide§nested"
	options["chainContent"] = body(member(0, "§hide§nested"), dependent)
	if leak, code := start(); leak != nil || code != chainLoop {
		return fmt.Errorf("hidden cycle %d", code)
	}
	options["chainContent"] = other
	options["chainNode"] = "moved"
	if s, code := start(); s != nil || code != badChain {
		return fmt.Errorf("accepted removed second member %d", code)
	}
	options["chainNode"] = autoTag
	s, code := start()
	if code != ok {
		return fmt.Errorf("start %d", code)
	}
	active = s
	defer func() { active = nil; s.close() }()
	wait := func() status {
		for i := 0; i < 200; i++ {
			r := command(`{"op":"chainStatus"}`)
			if !r.Testing {
				expectCardMember("chainCardStatus", r)
				return r
			}
			time.Sleep(25 * time.Millisecond)
		}
		return emptyStatus(0).withCode(testTimeout)
	}
	check := func(want int) error {
		for i := range hits {
			hits[i].Store(0)
		}
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		_, err := urltest.URLTest(ctx, target+"/generate_204", s.running.Instance().Box().Outbound().Default())
		if err != nil || hits[0].Load() != 1 || hits[want].Load() != 1 || hits[3-want].Load() != 0 {
			return fmt.Errorf("wrong live path for member %d hits [%d %d %d], %v", want, hits[0].Load(), hits[1].Load(), hits[2].Load(), err)
		}
		return nil
	}
	if a := wait(); a.Code != ok || a.Selected != -1 || a.Active != 2 || len(a.Delays) != 4 || a.Delays[2] <= 0 || a.Delays[1] <= a.Delays[2] || a.Delays[3] != -1 || !slices.Contains(a.Excluded, 0) {
		return fmt.Errorf("second group startup %d active=%d delays=%v excluded=%v", a.Code, a.Active, a.Delays, a.Excluded)
	}
	if err := check(2); err != nil {
		return err
	}
	if r := command(`{"op":"routeTest","target":"192.0.2.77:443","network":"tcp"}`); r.Code != ok || r.Route == nil ||
		!slices.Contains(r.Route.Chain, "chain") || !slices.Contains(r.Route.Chain, "node:0") {
		return fmt.Errorf("route projection %d %+v", r.Code, r.Route)
	}
	if r := command(`{"op":"chainTest","index":1}`); r.Code != ok || !r.Testing || command(`{"op":"chainCancel"}`).Testing {
		return errors.New("secondary scan could not be canceled")
	}
	if r := command(`{"op":"metadata","secondary":true,"index":2}`); r.Code != ok || r.Meta == nil || r.Meta.Protocol != "http" || r.Meta.Index != 2 || r.Meta.Port == 0 {
		return fmt.Errorf("secondary metadata missing: %+v", r.Meta)
	}
	if r := command(`{"op":"metadata","secondary":true,"index":2,"hidden":true}`); r.Code != ok || r.Meta.Port != 0 || r.Meta.Server.IP != "" {
		return errors.New("secondary metadata ignored privacy")
	}
	if mode == config.ChainStatusUnblocker {
		if r := command(`{"op":"locate","secondary":true,"index":2}`); r.Code != chainLoop {
			return errors.New("queried an entry as a public exit")
		}
	}
	// The only allowed transfer destination is this test's TLS fixture. Both
	// directions must stay on the selected group and leave the main group alone.
	child := s.proxies.chain
	child.mu.Lock()
	child.transferURL = target
	child.mu.Unlock()
	if r := command(`{"op":"chainSpeed","speed":{"size":1,"direction":"both","mask":"10"}}`); r.Code == ok || r.Testing {
		return errors.New("secondary accepted a plan with the wrong member count")
	}
	if r := command(`{"op":"chainSpeed","index":2,"speed":{"size":1,"direction":"both"}}`); !r.Testing || r.Code != ok {
		return fmt.Errorf("secondary transfer failed to start, code %d", r.Code)
	}
	if r := wait(); r.Code != ok || r.Downloads[2] <= 0 || r.Uploads[2] <= 0 || r.Active != 2 || r.Downloads[1] != 0 {
		return fmt.Errorf("secondary transfer results, code %d down=%v up=%v", r.Code, r.Downloads, r.Uploads)
	}
	if primary := command(`{"op":"status"}`); primary.Selected != 0 || primary.Downloads[0] != 0 || primary.Uploads[0] != 0 {
		return errors.New("secondary transfer altered primary")
	}
	if r := command(`{"op":"chainClearSpeed"}`); r.Code != ok || r.Active != 2 || r.Delays[2] <= 0 || r.Downloads[2] != 0 || r.Uploads[2] != 0 {
		return errors.New("secondary transfer reset changed routing or latency")
	}
	if chosen := command(`{"op":"chainSelect","index":1}`); chosen.Code != ok || chosen.Selected != 1 || command(`{"op":"status"}`).Selected != 0 {
		return errors.New("secondary selection changed primary")
	}
	wait()
	if err := check(1); err != nil {
		return err
	}
	if r := command(`{"op":"chainSelect","index":3}`); r.Code != unreachable || r.Selected != 1 {
		return errors.New("bad member replaced live selection")
	}
	if r := command(`{"op":"chainSelect","index":0}`); r.Code == ok {
		return errors.New("alias became live")
	}
	if r := command(`{"op":"chainTest","index":2}`); r.Code != ok || wait().Selected != 1 {
		return errors.New("manual scan changed selection")
	}
	if r := command(`{"op":"chainRollback"}`); r.Code != ok || r.Selected != -1 {
		return errors.New("rollback lost automatic mode")
	}
	if r := command(`{"op":"chainSelect","index":1}`); r.Code != ok || wait().Selected != 1 {
		return errors.New("manual reselect")
	}
	if r := command(`{"op":"chainSelect","index":-1}`); r.Code != ok || wait().Active != 2 {
		return errors.New("return to auto")
	}
	if err := check(2); err != nil {
		return err
	}
	listeners[2].Close()
	if r := command(`{"op":"chainTest","index":-1}`); r.Code != ok || wait().Active != 1 {
		return errors.New("failed automatic replacement")
	}
	if err := check(1); err != nil {
		return err
	}
	listeners[1].Close()
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	if _, err := urltest.URLTest(ctx, target+"/generate_204", s.running.Instance().Box().Outbound().Default()); err == nil {
		return errors.New("primary or direct leaked after both second hops went down")
	}
	return nil
}

func checkChain(mode string, shared bool, target string) error {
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
	// A second independent candidate refuses CONNECT. Its scan should
	// fail even while the selector is using a working pair of proxies.
	reject, err := localProxy("127.0.0.1:0", 'R', 0)
	if err != nil {
		return err
	}
	defer reject.Close()
	var hits atomic.Int32
	go entryProxy(entry, exit.Addr().String(), &hits)
	main, extra := entry, exit
	if mode == config.ChainStatusUnblocker {
		main, extra = exit, entry
	}
	member := func(ln net.Listener, label string) string {
		return fmt.Sprintf(`{"type":"http","tag":"%s","server":"127.0.0.1","server_port":%d}`, label, ln.Addr().(*net.TCPAddr).Port)
	}
	profile := func(parts ...string) string { return `{"outbounds":[` + strings.Join(parts, ",") + `]}` }
	mainNode := member(main, "chosen")
	pinned := member(extra, "fixed")
	broken := member(reject, "unavailable")
	body := profile(mainNode, broken)
	opts := fields{"chainStatus": mode, "mainProfileId": "main", "chainProfileId": "other", "chainNode": "fixed",
		"chainContent": profile(pinned), "testUrl": target + "/generate_204", "bestIndex": 0, "timeoutMs": 2000}
	expected := 0
	if shared {
		body = profile(pinned, member(extra, "alias"), mainNode, broken)
		opts["chainProfileId"] = "main"
		delete(opts, "chainContent")
		expected = 2
	}
	options := func() string { raw, _ := json.Marshal(opts); return string(raw) }
	if shared {
		for _, self := range []string{"fixed", "alias"} {
			if s, code := openWithSettings(1, body, self, os.TempDir(), options()); s != nil || code != chainLoop {
				return fmt.Errorf("accepted cycle: %d", code)
			}
		}
		if s, code := openWithSettings(1, profile(pinned), autoTag, os.TempDir(), options()); s != nil || code != chainLoop {
			return fmt.Errorf("accepted all cyclic nodes: %d", code)
		}
	}
	opts["chainNode"] = "absent"
	if s, code := openWithSettings(1, body, autoTag, os.TempDir(), options()); s != nil || code != badChain {
		return fmt.Errorf("missing hop returned code %d", code)
	}
	opts["chainNode"] = "fixed"
	scan, _ := json.Marshal(request{Op: "test", Index: -1, Content: body, Dir: os.TempDir(), Settings: options()})
	if !command(string(scan)).Testing {
		return errors.New("offline scan did not start")
	}
	offline, err := awaitResults()
	if err != nil {
		return fmt.Errorf("offline chain scan: %w", err)
	}
	if len(offline.Delays) != expected+2 || offline.Delays[expected] <= 0 ||
		offline.Delays[expected+1] != -1 || hits.Load() == 0 {
		return fmt.Errorf("offline chain: expected member %d, delays %v, first hop reached %d times",
			expected, offline.Delays, hits.Load())
	}
	s, code := openWithSettings(1, body, autoTag, os.TempDir(), options())
	if code != ok {
		return fmt.Errorf("start %d", code)
	}
	active = s
	defer func() { active = nil; s.close() }()
	state, err := awaitResults()
	if err != nil || state.Active != expected || state.Delays[expected] <= 0 || state.Delays[expected+1] != -1 || hits.Load() == 0 {
		return fmt.Errorf("initial state %d %v, first hop reached %d times", state.Active, state.Delays, hits.Load())
	}
	change := command(fmt.Sprintf(`{"op":"select","index":%d}`, expected+1))
	if change.Code != unreachable || change.Active != expected {
		return errors.New("broken chain replaced the active pair")
	}
	if shared {
		if s.proxies.out[0] != nil || s.proxies.out[1] != nil || state.Delays[0] != -1 || state.Delays[1] != -1 || command(`{"op":"select","index":0}`).Code != chainLoop {
			return errors.New("cyclic candidate selectable")
		}
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	before := hits.Load()
	if _, err = urltest.URLTest(ctx, target+"/generate_204", s.proxies.selector); err != nil || hits.Load() <= before {
		return errors.New("live selector did not dial through both proxies")
	}
	entry.Close()
	if _, err = urltest.URLTest(ctx, target+"/generate_204", s.proxies.selector); err == nil {
		return errors.New("exit remained reachable after entry failure")
	}
	return nil
}

func checkTLSSettings() error {
	var padded atomic.Bool
	target := httptest.NewUnstartedServer(http.HandlerFunc(testHTTP))
	target.TLS = &tls.Config{GetConfigForClient: func(hello *tls.ClientHelloInfo) (*tls.Config, error) {
		// RFC 7685 padding must be visible to the receiving TLS stack.
		padded.Store(strings.EqualFold(hello.ServerName, "mismatch.invalid") && slices.Contains(hello.Extensions, 0x15))
		return nil, nil
	}}
	target.StartTLS()
	defer target.Close()
	s, valid := readSettings(`{"tlsFragment":true,"tlsFragmentSize":"10-30","tlsFragmentSleep":"2-8","tlsFragmentPackets":"1-3",
 "tlsMixedSniCase":true,"tlsPadding":true,"tlsPaddingSize":"100-300"}`)
	if !valid {
		return errors.New("bad TLS settings")
	}
	for _, bad := range []string{`{"tlsFragmentSize":"0"}`, `{"tlsFragmentSleep":"300-10"}`, `{"tlsFragmentPackets":"2-4"}`, `{"tlsPaddingSize":"1501"}`} {
		if _, valid := readSettings(bad); valid {
			return errors.New("malformed TLS setting accepted")
		}
	}
	profile := fmt.Sprintf(`{"outbounds":[{"type":"trojan","tag":"check","server":"127.0.0.1","server_port":%d,
 "password":"fixture","tls":{"enabled":true,"server_name":"mismatch.invalid","utls":{"enabled":true,"fingerprint":"chrome"}},
 "transport":{"type":"ws","path":"/"}}]}`, target.Listener.Addr().(*net.TCPAddr).Port)
	nodes, code := parseNodes(profile)
	if code != ok {
		return fmt.Errorf("TLS parse %d", code)
	}
	plan, code := s.planChain(nodes, 0)
	if code != ok {
		return fmt.Errorf("TLS plan %d", code)
	}
	outs, code := plan.build(libbox.BaseContext(nil), nodes, s, new(option.Options), os.TempDir())
	if code != ok {
		return fmt.Errorf("TLS build %d", code)
	}
	client := outs[1].Options.(*option.TrojanOutboundOptions)
	f := client.TLSFragment
	t := client.TLS
	if !f.Enabled || f.Size != "10-30" || f.Sleep != "2-8" || f.Method != "range" || f.Range != "1-3" ||
		t.Insecure || t.ServerName != "mismatch.invalid" || t.UTLS.Fingerprint != "chrome" || t.TLSTricks == nil ||
		!t.TLSTricks.MixedCaseSNI || t.TLSTricks.PaddingMode != "random" || t.TLSTricks.PaddingSize != "100-300" {
		return errors.New("TLS settings did not survive the Hiddify builder")
	}
	nodes, code = parseNodes(profile)
	if code != ok {
		return fmt.Errorf("TLS reparse %d", code)
	}
	daemon, code := startProxy(-1, nodes, os.TempDir(), s, 0)
	if code != ok {
		return fmt.Errorf("TLS probe %d", code)
	}
	defer daemon.close()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	_, err := urltest.URLTest(ctx, target.URL+"/generate_204", daemon.proxies.out[0])
	if err == nil || errorCode(err, false) != 3 {
		return fmt.Errorf("TLS name mismatch classification %d", errorCode(err, false))
	}
	if !padded.Load() {
		return errors.New("missing TLS ClientHello padding or SNI")
	}
	fmt.Fprintln(output, "TLS transport settings, ClientHello padding and certificate mismatch rejection passed")
	return nil
}
