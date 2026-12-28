// Production selector and routing integration using local HTTP proxies.
// No fixture forwards to anything beyond the local TLS test server.
package main

import (
	"bufio"
	"context"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"strings"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/sagernet/gvisor/pkg/tcpip"
	"github.com/sagernet/gvisor/pkg/tcpip/adapters/gonet"
	"github.com/sagernet/gvisor/pkg/tcpip/header"
	"github.com/sagernet/gvisor/pkg/tcpip/stack"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/trafficcontrol"
	rules "github.com/sagernet/sing-box/route/rule"
	"github.com/sagernet/sing-tun"
	M "github.com/sagernet/sing/common/metadata"
)

const downloadSize = 256 << 10
const uploadSize = 128 << 10

func testHTTP(w http.ResponseWriter, r *http.Request) {
	switch r.URL.Path {
	case "/generate_204":
		w.WriteHeader(204)
	case "/__down":
		if r.URL.Query().Get("bytes") == "1048576" {
			_, _ = w.Write(make([]byte, 1<<20))
			return
		}
		if r.URL.Query().Get("bytes") != "262144" {
			w.WriteHeader(400)
			return
		}
		_, _ = w.Write(make([]byte, downloadSize))
	case "/__up":
		if n, err := io.Copy(io.Discard, r.Body); err != nil || n != uploadSize && n != 1<<20 {
			w.WriteHeader(400)
			return
		}
		w.WriteHeader(204)
	default:
		w.WriteHeader(404)
	}
}

func serveProxy(c net.Conn, target string, id byte, delay time.Duration) {
	servePolicyProxy(c, target, id, delay, nil)
}

func servePolicyProxy(c net.Conn, target string, id byte, delay time.Duration, fault *policyProxy) {
	defer c.Close()
	c.SetDeadline(time.Now().Add(10 * time.Second))
	reader := bufio.NewReader(c)
	r, err := http.ReadRequest(reader)
	if err != nil || r.Method != "CONNECT" {
		return
	}
	// Never dial the virtual TUN destination. Reply with this proxy's ID.
	dst, parseErr := netip.ParseAddrPort(r.Host)
	if fault != nil && parseErr == nil && netip.MustParsePrefix("192.0.2.0/24").Contains(dst.Addr()) {
		if dst.Port() == 443 {
			// A TLS alert is an answer. No genuine site or DNS lookup.
			fault.proofs.Add(1)
			fmt.Fprint(c, "HTTP/1.1 200 OK\r\n\r\n")
			_, _ = reader.ReadByte()
			if fault.waitProof.Load() {
				_, _ = io.Copy(io.Discard, reader)
				return
			}
			if !fault.pingOnly.Load() {
				_, _ = c.Write([]byte{21, 3, 3, 0, 2, 2, 40})
			}
			return
		}
		if dst.Port() == 8080 && fault.pingOnly.Load() {
			fmt.Fprint(c, "HTTP/1.1 200 OK\r\n\r\n")
			_, _ = reader.ReadByte()
			// A loopback FIN can outrun the sender's Write callback. Allow
			// the fork to mark the request sent before closing unanswered.
			time.Sleep(10 * time.Millisecond)
			return
		}
	}
	if r.Host == "fake-flow.invalid:8080" || (parseErr == nil && dst.Port() == 8080 &&
		netip.MustParsePrefix("192.0.2.0/24").Contains(dst.Addr())) {
		fmt.Fprint(c, "HTTP/1.1 200 OK\r\n\r\n")
		for {
			if _, err := reader.ReadByte(); err != nil {
				return
			}
			if _, err := c.Write([]byte{id}); err != nil {
				return
			}
		}
	}
	if r.Host != target {
		fmt.Fprint(c, "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n")
		return
	}
	time.Sleep(delay)
	upstream, err := net.DialTimeout("tcp4", target, time.Second)
	if err != nil {
		return
	}
	defer upstream.Close()
	upstream.SetDeadline(time.Now().Add(10 * time.Second))
	fmt.Fprint(c, "HTTP/1.1 200 OK\r\n\r\n")
	// Forward a cancelled POST's EOF. Otherwise httptest tries to drain
	// its body while this fixture waits for a response that can't arrive.
	go func() {
		_, _ = io.Copy(upstream, reader)
		_ = upstream.(*net.TCPConn).CloseWrite()
	}()
	_, _ = io.Copy(c, upstream)
}

func localProxy(target string, id byte, delay time.Duration) (net.Listener, error) {
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return nil, err
	}
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go serveProxy(c, target, id, delay)
		}
	}()
	return ln, nil
}

func awaitResults() (status, error) {
	deadline := time.Now().Add(6 * time.Second)
	for time.Now().Before(deadline) {
		s := command(`{"op":"status"}`)
		if !s.Testing {
			if s.Code != 0 {
				return s, fmt.Errorf("command code %d", s.Code)
			}
			return s, nil
		}
		time.Sleep(10 * time.Millisecond)
	}
	return status{}, errors.New("scan timeout")
}

func testImportReport() error {
	const good = "socks://127.0.0.1:1080#Demo"
	const unknown = "unsupported-secret://user:secret@example.invalid/node"
	const invalid = "vless://secret@example.invalid:443?type=nonesuch#secret"
	const nested = "https://example.invalid/subscription/secret"
	const usage = "vless://fake@127.0.0.1:443?type=tcp&sni=fake_ip_for_sub_link#10GB"
	const mixed = `{"outbounds":[
 {"type":"socks","tag":"Demo","server":"127.0.0.1","server_port":1080},
 {"type":"http","tag":"Other","server":"127.0.0.1","server_port":1081},
 {"type":"http","tag":"secret","server":"127.0.0.1","server_port":1081,"detour":"Demo"},
 {"type":"socks","tag":"bad","server":"127.0.0.1","server_port":"secret"},
 {"type":"socks","tag":"no-server","server_port":1082},
 {"type":"unknown-secret","tag":"secret1"},
 {"type":"selector","tag":"group","outbounds":["Demo"]},
 {"type":"direct","tag":"direct"},
 {"type":"http","tag":"helper §hide§","server":"127.0.0.1","server_port":1083}
 ],"endpoints":[{"type":"unknown-secret","tag":"secret2"}]}`
	for i, tc := range []struct {
		input, tags string
		code        int
		want        importReport
	}{
		{good + "\n# header\n" + usage, "Demo", ok, importReport{}},
		{good + "\n" + unknown, "Demo", ok, importReport{Unsupported: 1, Reason: "unsupportedScheme"}},
		{good + "\n" + invalid, "Demo", ok, importReport{Invalid: 1, Reason: "transport"}},
		{base64.StdEncoding.EncodeToString([]byte(good + "\n" + unknown + "\n" + invalid)), "Demo", ok,
			importReport{Unsupported: 1, Invalid: 1, Reason: "unsupportedScheme"}},
		{good + "\n" + nested + "\n" + nested, "Demo", ok, importReport{Unsupported: 2, Reason: "nested"}},
		{invalid + "\n" + unknown + "\n" + usage, "", parseFailed, importReport{Invalid: 1, Unsupported: 1, Reason: "transport"}},
		{"<!DOCTYPE html><body>secret", "", parseFailed, importReport{Reason: "html"}},
		{mixed, "Demo,Other,secret,group", ok, importReport{Invalid: 2, Unsupported: 2}},
		{filterPrefix + `{"keepNames":["Demo"]}` + "\n" + mixed, "Demo", ok,
			importReport{Invalid: 2, Unsupported: 2, Filtered: 3}},
		{filterPrefix + `{"dropNames":[".*"]}` + "\n" + mixed, "", noNodes,
			importReport{Invalid: 2, Unsupported: 2, Filtered: 4}},
		{`{"outbounds":[{"type":"direct","tag":"direct"}]}`, "", noNodes, importReport{}},
		{`{"type":"unknown-secret","tag":"secret"}`, "", parseFailed, importReport{Reason: "unsupportedScheme"}},
		{`{"type":"socks","server":"127.0.0.1","server_port":1080,"detour":"secret"}`, "", parseFailed,
			importReport{Reason: "dependency"}},
		{"proxies:\n - {name: secret, type: snell, server: 127.0.0.1, port: 1080}", "", parseFailed,
			importReport{Reason: "unsupportedScheme"}},
	} {
		var got importReport
		nodes, code := readProfile(tc.input, nil, &got)
		var tags []string
		for _, node := range nodes {
			tags = append(tags, node.Tag)
		}
		if got != tc.want || code != tc.code || strings.Join(tags, ",") != tc.tags {
			return fmt.Errorf("import report case %d got code %d, counts %d/%d/%d/%d, nodes %d", i,
				code, got.Invalid, got.Unsupported, got.Dependent, got.Filtered, len(nodes))
		}
	}
	fmt.Fprintln(output, "Import counts, sanitized failures, filtered and auxiliary entries passed")
	return nil
}

func testProfileFilter() error {
	if err := testImportReport(); err != nil {
		return err
	}
	const body = `{"outbounds":[
 {"type":"socks","tag":"🇯🇵 Test","server":"127.0.0.1","server_port":4101},
 {"type":"socks","tag":"🇯🇵 Copy","server":"127.0.0.1","server_port":4101},
 {"type":"http","tag":"🇩🇪 HTTPS","server":"127.0.0.1","server_port":4102,"tls":{"enabled":true}},
 {"type":"http","tag":"[VIP","server":"127.0.0.1","server_port":4103}] }`
	const all = "🇯🇵 Test,🇯🇵 Copy,🇩🇪 HTTPS,[VIP"
	for _, tc := range []struct{ rules, want string }{
		{"", all}, {"{}", all}, {`{"dropDuplicates":false,"keepNames":[]}`, all},
		{`{"keepNames":["test$","https"],"dropNames":["test"]}`, "🇩🇪 HTTPS"},
		{`{"keepNames":["[VIP"]}`, "[VIP"},
		{`{"keepProtocols":["socks"],"dropCountries":["DE"]}`, "🇯🇵 Test,🇯🇵 Copy"},
		{`{"keepCountries":["DE","JP"],"dropProtocols":["socks"]}`, "🇩🇪 HTTPS"},
		{`{"dropCountries":["JP"]}`, "🇩🇪 HTTPS,[VIP"},
		{`{"dropDuplicates":true}`, "🇯🇵 Test,🇩🇪 HTTPS,[VIP"},
		{`{"dropInsecure":true}`, "🇩🇪 HTTPS"},
		{`{"keepProtocols":["socks"],"dropInsecure":true}`, ""},
		{`{"dropNames":[".*"]}`, ""},
	} {
		input := body
		if tc.rules != "" {
			input = filterPrefix + tc.rules + "\n" + body
		}
		nodes, code := parseNodes(input)
		var tags []string
		for _, n := range nodes {
			tags = append(tags, n.Tag)
		}
		if strings.Join(tags, ",") != tc.want || tc.want == "" && code != noNodes || tc.want != "" && code != ok {
			return fmt.Errorf("profile filter %s returned code %d and %v", tc.rules, code, tags)
		}
	}
	for i, rule := range []string{
		`{}{}`, `[]`, `{"dropNames":null}`, `{"keepNames":[null]}`, `{"dropInsecure":1}`,
		`{"dropNames":[],"dropNames":[]}`, `{"keepCountries":["JPX"]}`, `{"DropDuplicates":true}`,
		`{"keepProtocols":["☁"]}`, `{"keepNames":["` + strings.Repeat("x", 513) + `"]}`,
		`{"dropNames":[` + strings.Repeat(`"x",`, 32) + `"y"]}`, strings.Repeat(" ", 64<<10) + "{}",
		"{}\n \uFEFF" + filterPrefix + "{}",
	} {
		if _, code := parseNodes(filterPrefix + rule + "\n" + body); code != parseFailed {
			return fmt.Errorf("invalid filter %d returned %d", i, code)
		}
	}
	opts, valid := readSettings(`{"chainStatus":"unblocker","mainProfileId":"a","chainProfileId":"b","chainNode":"[VIP"}`)
	opts.ChainContent = filterPrefix + "{\"dropInsecure\":true}\n" + body
	nodes, code := parseNodes(body)
	if !valid || code != ok {
		return errors.New("invalid filter chain fixture")
	}
	if _, code = opts.planChain(nodes, 0); code != badChain {
		return errors.New("chain accepted an excluded hop")
	}
	fmt.Fprintln(output, "Profile filters, no matches, invalid headers and excluded chain hop passed")
	return nil
}

func testController() error {
	// Simulate a sleeping UI, then reconcile the manager's bounded snapshot.
	counts := newNodeCounters(2)
	row := &trafficcontrol.TrackerMetadata{Upload: new(atomic.Int64), Download: new(atomic.Int64)}
	row.Upload.Store(3)
	row.Download.Store(5)
	for n := 0; n < 4000; n++ {
		id := min(n, 2999)
		if n >= 3000 {
			id = n - 1000
		}
		row.ID[0], row.ID[1] = byte(id), byte(id>>8)
		counts.add(row, id%2)
	}
	if got := counts.snapshot(); got[0] != 12000 || got[1] != 12000 || len(counts.seen) > 2048 {
		return errors.New("node totals lost background connections or counted closed flows twice")
	}
	if err := testProfileFilter(); err != nil {
		return err
	}
	target := httptest.NewTLSServer(http.HandlerFunc(testHTTP))
	defer target.Close()
	pool := x509.NewCertPool()
	pool.AddCert(target.Certificate())
	x509.SetFallbackRoots(pool)
	host := strings.TrimPrefix(target.URL, "https://")
	slow, err := localProxy(host, 'A', 230*time.Millisecond)
	if err != nil {
		return err
	}
	defer slow.Close()
	fast, err := localProxy(host, 'B', 0)
	if err != nil {
		return err
	}
	defer fast.Close()
	dead, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	dead.Close()
	// An extra candidate before index 0 must disappear from both the offline
	// scanner and the online selector. The handover below verifies indices.
	profile := filterPrefix + "{\"dropNames\":[\"^excluded$\"]}\n" + fmt.Sprintf(`{"outbounds":[
 {"type":"http","tag":"excluded","server":"127.0.0.1","server_port":1},
 {"type":"http","tag":"unavailable","server":"127.0.0.1","server_port":%d},
 {"type":"http","tag":"slow","server":"loop.invalid","server_port":%d},
 {"type":"http","tag":"fast","server":"127.0.0.1","server_port":%d}]}`,
		dead.Addr().(*net.TCPAddr).Port, slow.Addr().(*net.TCPAddr).Port, fast.Addr().(*net.TCPAddr).Port)
	raw := fmt.Sprintf(`{"mtu":1350,"ipv6":false,"concurrency":2,"dns":"quad9",
 "testUrl":"%s/generate_204","timeoutMs":2500,"toleranceMs":20,
 "bestIndex":0,"final":"block","bypassLan":true,"rules":[
 {"enabled":true,"outbound":"proxy","ipCidrs":["192.0.2.2","10.1.0.0/16"],"network":"tcp","ports":["80","8080:8090"]},
 {"enabled":true,"outbound":"direct","domainSuffixes":["*.local.invalid"],"network":"all"},
 {"enabled":true,"outbound":"block","domains":["cp.cloudflare.com","www.gstatic.com"]}]}`, target.URL)
	for i, idx := range []int{-1, 1} {
		r, _ := json.Marshal(request{Op: "test", Index: idx, Content: profile, Dir: os.TempDir(), Settings: raw})
		if state := command(string(r)); state.Code != 0 || !state.Testing {
			return fmt.Errorf("offline scan %d did not start", i)
		}
		s, err := awaitResults()
		if err != nil {
			return err
		}
		if s.Active != -1 || len(s.Delays) != 3 || s.Delays[0] != -1 || s.Delays[1] < 150 || s.Delays[2] <= 0 || s.Delays[1] < s.Delays[2] {
			return fmt.Errorf("unexpected offline timing %v", s.Delays)
		}
	}
	fmt.Fprintln(output, "Offline HTTPS scan, single-node retest and result retention passed")
	if err := testDeadline(host, target.URL); err != nil {
		return err
	}
	s, code := openWithSettings(1, profile, autoTag, os.TempDir(), raw)
	if code != 0 {
		return fmt.Errorf("online startup code %d", code)
	}
	active = s
	defer func() { active = nil; s.close() }()
	state, err := awaitResults()
	if err != nil {
		return err
	}
	if state.Active != 2 || state.Selected != -1 || link.ingress.MTU() != 1350 {
		return fmt.Errorf("failed auto recovery, active %d delays %v", state.Active, state.Delays)
	}
	if err = testRules(s.proxies.router); err != nil {
		return err
	}
	if err = testPolicyReload(raw, s); err != nil {
		return err
	}
	for _, direction := range [][2]int{{0, downloadSize}, {uploadSize, 0}} {
		if measure(context.Background(), s.proxies.out[2], target.URL, 3*time.Second, direction[0], direction[1]) <= 0 {
			return errors.New("local HTTPS transfer failed")
		}
	}
	if !command(`{"op":"speed","index":0,"speed":{"direction":"both","size":1}}`).Testing {
		return errors.New("speed command failed")
	}
	state, err = awaitResults()
	if err != nil || state.Downloads[0] != -1 || state.Uploads[0] != -1 || state.Downloads[1] != 0 || state.Active != 2 {
		return errors.New("transfer status failed")
	}
	if err := testManualTransfers(s, target.URL); err != nil {
		return err
	}
	fmt.Fprintln(output, "Automatic recovery, settings, route matching, queued manual speeds and local HTTPS transfers passed")
	return testHandover()
}

func testManualTransfers(s *session, target string) error {
	s.nodes.transferURL = target
	for _, q := range []string{
		`{"op":"speed","speed":{"direction":"upload","size":2,"mask":"001"}}`,
		`{"op":"speed","speed":{"direction":"unknown","size":1,"mask":"001"}}`,
		`{"op":"speed","speed":{"direction":"download","size":1,"fastest":[1,1]}}`,
		`{"op":"speed","speed":{"direction":"download","size":1,"mask":"00"}}`,
	} {
		if got := command(q); got.Code != badRequest || got.Testing {
			return errors.New("manual test accepted an invalid plan")
		}
	}
	for _, q := range []string{
		`{"op":"speed","speed":{"direction":"download","size":1,"fastest":[2,1]}}`,
		`{"op":"speed","speed":{"direction":"upload","size":1,"mask":"001"}}`,
		`{"op":"speed","index":2,"speed":{"direction":"both","size":1}}`,
	} {
		started := command(q)
		if !started.Testing || started.Code != ok || (started.Downloads[2] != -3 && started.Uploads[2] != -3) {
			return fmt.Errorf("missing speed queue: %+v", started)
		}
		r, err := awaitResults()
		if err != nil || r.Active != 2 || r.Downloads[2] <= 0 || r.Uploads[1] != 0 ||
			(strings.Contains(q, "download") && r.Uploads[2] != 0) ||
			(!strings.Contains(q, "download") && r.Uploads[2] <= 0) {
			return fmt.Errorf("wrong manual transfer results: %+v", r)
		}
	}
	r := command(`{"op":"clearSpeed"}`)
	if r.Code != ok || r.Downloads[2] != 0 || r.Uploads[2] != 0 || r.Active != 2 || r.Delays[2] < 1 {
		return fmt.Errorf("clear speed changed route or latency: %+v", r)
	}
	return nil
}

func testDeadline(host, testURL string) error {
	stalled, err := localProxy(host, 'T', 4*time.Second)
	if err != nil {
		return err
	}
	defer stalled.Close()
	profile := fmt.Sprintf(`{"outbounds":[{"type":"http","tag":"#hdy-auto#","server":"127.0.0.1","server_port":%d}]}`,
		stalled.Addr().(*net.TCPAddr).Port)
	nodes, code := parseNodes(profile)
	if code != ok || len(nodes) != 1 || nodes[0].Tag == autoTag {
		return errors.New("reserved auto tag collision")
	}
	options := fmt.Sprintf(`{"testUrl":"%s/generate_204","timeoutMs":1000}`, testURL)
	r, _ := json.Marshal(request{Op: "test", Index: 0, Content: profile, Dir: os.TempDir(), Settings: options})
	start := time.Now()
	if state := command(string(r)); state.Code != ok || !state.Testing {
		return errors.New("timeout test did not start")
	}
	state, err := awaitResults()
	if err != nil || len(state.Delays) != 1 || state.Delays[0] != -1 || time.Since(start) > 3*time.Second {
		return errors.New("probe timeout did not cancel a stalled proxy")
	}
	fmt.Fprintln(output, "Probe timeout, reserved label and offline profile isolation passed")
	return nil
}

func testPolicyReload(raw string, s *session) error {
	original := link
	var changed map[string]any
	if err := json.Unmarshal([]byte(raw), &changed); err != nil {
		return err
	}
	changed["rules"] = []fields{{"enabled": true, "outbound": "block", "domains": []string{"blocked.invalid"}}}
	changed["dns"] = "google"
	updated, _ := json.Marshal(changed)
	call := func(settings string) int {
		data, _ := json.Marshal(request{Op: "reload", Settings: settings})
		return command(string(data)).Code
	}
	if code := call(string(updated)); code != 0 || link != original || testRules(s.proxies.router) == nil {
		return fmt.Errorf("policy hot reload did not change routes in place, code=%d", code)
	}
	if call(raw) != 0 || testRules(s.proxies.router) != nil || link != original {
		return fmt.Errorf("policy restore failed")
	}
	if call("{") != badRequest || call("{}") != rebuildRequired || testRules(s.proxies.router) != nil {
		return fmt.Errorf("unsafe policy reload")
	}
	fmt.Fprintln(output, "Hot reload: live DNS and route changes, restore, invalid settings, original TUN")
	return nil
}

func testBlocker() error {
	for _, allow := range []bool{false, true} {
		s, code := openBlocker(1, allow)
		if code != 0 {
			return fmt.Errorf("blocker start failed %d", code)
		}
		for _, addr := range []string{"192.168.10.8:80", "172.19.0.2:53", "203.0.113.8:443", "[2001:db8::8]:443", "[fdfe:dcba:9876::1]:53", "198.18.0.1:53", "[fc00::1]:443", "[fd00::7]:80"} {
			meta := adapter.InboundContext{Inbound: "vpn", Destination: M.ParseSocksaddr(addr), Network: "tcp"}
			found := ""
			for _, rule := range s.engine.Router().Rules() {
				meta.ResetRuleCache()
				if rule.Match(&meta) && adapter.IsFinalAction(rule.Action()) {
					found = rule.Action().Type()
					break
				}
			}
			want := "reject"
			if allow && (addr == "192.168.10.8:80" || addr == "[fd00::7]:80") {
				want = "route"
			}
			if found != want {
				return fmt.Errorf("blocked %s (allow LAN=%v) got %s want %s", addr, allow, found, want)
			}
		}
		if err := s.close(); err != nil {
			return err
		}
	}
	fmt.Fprintln(output, "Kill switch: dual stack block, LAN exception, DNS and synthetic IPs")
	return nil
}

func testRules(router adapter.Router) error {
	for _, tc := range []struct{ host, ip, network, want string }{
		{"", "10.1.0.4:8081", "tcp", selectedTag},
		{"", "10.1.0.4:8081", "udp", directTag},
		{"", "10.1.0.4:8091", "tcp", directTag},
		{"", "192.0.2.2:80", "tcp", selectedTag},
		{"", "192.0.2.2:81", "tcp", "reject"},
		{"test.local.invalid", "192.0.2.3:443", "tcp", directTag},
		{"cp.cloudflare.com", "192.0.2.3:443", "tcp", selectedTag},
		{"www.gstatic.com", "192.0.2.3:443", "tcp", selectedTag},
		{"", "172.19.0.2:53", "udp", "hijack-dns"},
		{"", "[2001:db8::1]:443", "tcp", "reject"},
	} {
		meta := adapter.InboundContext{Inbound: "vpn", Destination: M.ParseSocksaddr(tc.ip), Network: tc.network, Domain: tc.host, IPVersion: 4}
		if meta.Destination.Addr.Is6() {
			meta.IPVersion = 6
		}
		found := ""
		for _, rule := range router.Rules() {
			meta.ResetRuleCache()
			if !rule.Match(&meta) || !adapter.IsFinalAction(rule.Action()) {
				continue
			}
			found = rule.Action().Type()
			if a, ok := rule.Action().(*rules.RuleActionRoute); ok {
				found = a.Outbound
			}
			break
		}
		if found != tc.want {
			return fmt.Errorf("route %s %s %s got %s want %s", tc.host, tc.ip, tc.network, found, tc.want)
		}
	}
	return nil
}

// Inject a stale transport once, then require a fresh dial through the real
// lazy HTTP outbound. The TUN continues using the real selector throughout.
type handoffMember struct {
	adapter.LazyOutbound
	stale  atomic.Bool
	resets atomic.Int32
}

func (m *handoffMember) DialContext(ctx context.Context, network string, destination M.Socksaddr) (net.Conn, error) {
	if m.stale.Load() {
		return nil, syscall.ECONNRESET
	}
	return m.LazyOutbound.DialContext(ctx, network, destination)
}

func (m *handoffMember) InterfaceUpdated(ctx context.Context) {
	m.resets.Add(1)
	m.stale.Store(false)
	m.LazyOutbound.(adapter.InterfaceUpdateListener).InterfaceUpdated(ctx)
}

func testHandover() error {
	client, err := tun.NewGVisorStack(link.client)
	if err != nil {
		return err
	}
	defer client.Close()
	src := tun.AddressFromAddr(netip.MustParseAddr("172.19.0.1"))
	if e := client.AddProtocolAddress(tun.DefaultNIC, tcpip.ProtocolAddress{Protocol: header.IPv4ProtocolNumber, AddressWithPrefix: src.WithPrefix()}, stack.AddressProperties{}); e != nil {
		return errors.New(e.String())
	}
	target := tcpip.FullAddress{NIC: tun.DefaultNIC, Addr: tun.AddressFromAddr(netip.MustParseAddr("192.0.2.2")), Port: 8080}
	ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
	defer cancel()
	dial := func() (net.Conn, error) {
		return gonet.DialTCPWithBind(ctx, client, tcpip.FullAddress{NIC: tun.DefaultNIC, Addr: src}, target, header.IPv4ProtocolNumber)
	}
	check := func(conn net.Conn, expected byte) bool {
		conn.SetDeadline(time.Now().Add(2 * time.Second))
		if _, err := conn.Write([]byte{'x'}); err != nil {
			return false
		}
		var reply [1]byte
		_, err := io.ReadFull(conn, reply[:])
		return err == nil && reply[0] == expected
	}
	old, err := dial()
	if err != nil {
		return err
	}
	defer old.Close()
	if !check(old, 'B') {
		return errors.New("initial selection not routed")
	}
	if state := command(`{"op":"select","index":0}`); state.Code != unreachable || state.Active != 2 {
		return errors.New("failed node displaced working member")
	}
	if !command(`{"op":"test","index":1}`).Testing || command(`{"op":"cancel"}`).Testing {
		return errors.New("cancel failed")
	}
	if !command(`{"op":"test"}`).Testing {
		return errors.New("batch failed")
	}
	if state := command(`{"op":"select","index":1}`); state.Code != 0 || state.Selected != 1 || state.Active != 1 {
		return errors.New("validated switch failed")
	}
	if !check(old, 'B') {
		return errors.New("switch interrupted old flow")
	}
	fresh, err := dial()
	if err != nil {
		return err
	}
	defer fresh.Close()
	if !check(fresh, 'A') {
		return errors.New("new flow did not switch")
	}
	active.nodes.wg.Wait()
	lazy, ok := active.proxies.out[1].(adapter.LazyOutbound)
	if !ok || !lazy.Loaded() {
		return errors.New("live proxy was not retained")
	}
	member := &handoffMember{LazyOutbound: lazy}
	active.proxies.out[1] = member
	queried.Store(false)
	command(`{"op":"test","index":1}`)
	state, err := awaitResults()
	if err != nil || state.Delays[1] <= 0 || queried.Load() {
		return errors.New("bootstrap DNS cache was not warm")
	}
	for _, stale := range []bool{false, true} {
		member.stale.Store(stale)
		queried.Store(false)
		command(`{"op":"network"}`)
		state, err = awaitResults()
		if err != nil || state.Active != 1 || state.Delays[1] <= 0 || !check(fresh, 'A') || !check(old, 'B') {
			return errors.New("network change disturbed manual selection or healthy flows")
		}
		if !queried.Load() {
			return errors.New("bootstrap DNS cache survived handoff")
		}
		if (!stale && member.resets.Load() != 0) || (stale && member.resets.Load() != 1) {
			return errors.New("wrong outbound reset count after network change")
		}
	}
	fmt.Fprintln(output, "Bootstrap cache invalidation and selective stale outbound retry passed")
	if state = command(`{"op":"rollback"}`); state.Code != 0 || state.Selected != -1 || state.Active != 2 || !check(fresh, 'A') {
		return errors.New("rollback failed")
	}
	fmt.Fprintln(output, "TUN handover, failure rollback, active connections, network refresh and cancellation passed")
	return nil
}
