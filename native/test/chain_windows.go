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
		for _, shared := range []bool{false, true} {
			if err := checkChain(mode, shared, target.URL); err != nil {
				return fmt.Errorf("chain %s shared=%t: %w", mode, shared, err)
			}
		}
	}
	fmt.Fprintln(output, "Two-hop HTTPS for both orders and subscription layouts, cycle exclusion and fail-closed routing passed")
	return checkTLSSettings()
}

func entryProxy(ln net.Listener, exit string, hits *atomic.Int32) {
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
			if err != nil || req.Method != "CONNECT" || req.Host != exit {
				return
			}
			next, err := net.DialTimeout("tcp4", exit, time.Second)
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
