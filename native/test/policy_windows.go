// A Windows-only client on the opposite side of the production gVisor TUN.
// Each HTTP CONNECT proxy echoes its own letter, not a controller result.
// The only real dial performed by a proxy is to the local HTTPS probe server.
package main

import (
	"context"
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
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/sagernet/gvisor/pkg/tcpip"
	"github.com/sagernet/gvisor/pkg/tcpip/adapters/gonet"
	"github.com/sagernet/gvisor/pkg/tcpip/header"
	"github.com/sagernet/gvisor/pkg/tcpip/stack"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-tun"
	M "github.com/sagernet/sing/common/metadata"
)

type policyProxy struct {
	net.Listener
	pingOnly  atomic.Bool
	waitProof atomic.Bool
	proofs    atomic.Int32
	delay     atomic.Int64
	mu        sync.Mutex
	down      bool
	flows     map[net.Conn]bool
}

func startPolicyProxy(host string, id byte, ms int) *policyProxy {
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		panic(err)
	}
	p := &policyProxy{Listener: listener, flows: make(map[net.Conn]bool)}
	p.delay.Store(int64(ms))
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			p.mu.Lock()
			if p.down {
				p.mu.Unlock()
				conn.Close()
				continue
			}
			p.flows[conn] = true
			p.mu.Unlock()
			go func() {
				servePolicyProxy(conn, host, id, time.Duration(p.delay.Load())*time.Millisecond, p)
				p.mu.Lock()
				delete(p.flows, conn)
				p.mu.Unlock()
			}()
		}
	}()
	return p
}

func (p *policyProxy) outage(down bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.down = down
	if down {
		for conn := range p.flows {
			conn.Close()
		}
	}
}

func policyClient() *stack.Stack {
	client, err := tun.NewGVisorStack(link.client)
	if err != nil {
		panic(err)
	}
	src := tun.AddressFromAddr(netip.MustParseAddr("172.19.0.1"))
	if e := client.AddProtocolAddress(tun.DefaultNIC,
		tcpip.ProtocolAddress{Protocol: header.IPv4ProtocolNumber, AddressWithPrefix: src.WithPrefix()},
		stack.AddressProperties{}); e != nil {
		client.Close()
		panic(e.String())
	}
	return client
}

func tryPolicyDial(client *stack.Stack, target byte) (net.Conn, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	src := tcpip.FullAddress{NIC: tun.DefaultNIC, Addr: tun.AddressFromAddr(netip.MustParseAddr("172.19.0.1"))}
	ip := netip.AddrFrom4([4]byte{192, 0, 2, target})
	dst := tcpip.FullAddress{NIC: tun.DefaultNIC, Addr: tun.AddressFromAddr(ip), Port: 8080}
	return gonet.DialTCPWithBind(ctx, client, src, dst, header.IPv4ProtocolNumber)
}

func policyDial(client *stack.Stack, target byte) net.Conn {
	conn, err := tryPolicyDial(client, target)
	if err != nil {
		panic(err)
	}
	return conn
}

func policyEcho(conn net.Conn) byte {
	conn.SetDeadline(time.Now().Add(2 * time.Second))
	if _, err := conn.Write([]byte{'x'}); err != nil {
		return 0
	}
	var id [1]byte
	if _, err := io.ReadFull(conn, id[:]); err != nil {
		return 0
	}
	return id[0]
}

func policyDialID(client *stack.Stack, target byte) byte {
	conn := policyDial(client, target)
	defer conn.Close()
	id := policyEcho(conn)
	if id == 0 {
		panic(fmt.Sprintf("no proxy reply to 192.0.2.%d", target))
	}
	return id
}

func expectDisconnected(conn net.Conn) {
	if err := conn.SetDeadline(time.Now().Add(3 * time.Second)); err != nil {
		panic(err)
	}
	_, err := conn.Write([]byte{'x'})
	if err == nil {
		var b [1]byte
		_, err = io.ReadFull(conn, b[:])
	}
	var nerr net.Error
	if err == nil || errors.As(err, &nerr) && nerr.Timeout() {
		panic(fmt.Sprintf("expected a closed flow after proxy disconnect, got %v", err))
	}
}

func policyWait() status {
	state, err := awaitResults()
	if err != nil {
		panic(err)
	}
	return state
}

func policyCommand(op string, index int) status {
	b, _ := json.Marshal(request{Op: op, Index: index})
	state := command(string(b))
	if state.Code != ok {
		panic(fmt.Sprintf("policy command %s %d failed: %+v", op, index, state))
	}
	return policyWait()
}

type policyRun struct {
	client         *stack.Stack
	proxies        []*policyProxy
	mode, strategy string
}

func (r policyRun) expect(state status, id byte) {
	got := policyDialID(r.client, 2)
	if got != id || state.Active != int(id-'A') || state.Selected != -1 || state.Distributed || state.Recent != -1 {
		panic(fmt.Sprintf("%s/%s expected automatic %c, got %c: %+v", r.mode, r.strategy, id, got, state))
	}
}

func withPolicy(target string, mode, strategy string, preferred bool, timings []int, check func(policyRun, status), overrides ...fields) {
	r := policyRun{mode: mode, strategy: strategy}
	var outbounds []map[string]any
	for i, delay := range timings {
		id := byte('A' + i)
		tag := string(id)
		if preferred && id == 'C' {
			tag += " §default§"
		}
		p := startPolicyProxy(strings.TrimPrefix(target, "https://"), id, delay)
		defer p.outage(true)
		defer p.Close()
		r.proxies = append(r.proxies, p)
		outbounds = append(outbounds, map[string]any{"type": "http", "tag": tag, "server": "127.0.0.1",
			"server_port": p.Addr().(*net.TCPAddr).Port})
	}
	profile, _ := json.Marshal(map[string]any{"outbounds": outbounds})
	settings := map[string]any{"autoMode": mode, "balancerStrategy": strategy,
		"testUrl": target + "/generate_204", "timeoutMs": 2500, "toleranceMs": 0, "concurrency": 4}
	if mode == "first" || mode == "first-alive" {
		// A previously fast node must not displace profile order or §default§.
		settings["bestIndex"] = 1
	}
	for _, extra := range overrides {
		for key, value := range extra {
			settings[key] = value
		}
	}
	options, _ := json.Marshal(settings)
	s, code := openWithSettings(1, string(profile), autoTag, os.TempDir(), string(options))
	if code != ok {
		panic(fmt.Sprintf("cannot start %s/%s: %d", mode, strategy, code))
	}
	active = s
	defer func() { active = nil; s.close() }()
	r.client = policyClient()
	defer r.client.Close()
	check(r, policyWait())
}

func testPriority(r policyRun, state status) {
	r.expect(state, 'C')
	conn := policyDial(r.client, 2)
	defer conn.Close()
	if policyEcho(conn) != 'C' {
		panic("preferred outlet not used")
	}
	r.proxies[2].outage(true)
	expectDisconnected(conn)
	// C is gone. A comes before B in profile order, although B is faster.
	state = policyCommand("network", -1)
	if state.Delays[2] >= 0 || state.Delays[1] <= 0 || state.Delays[0] <= state.Delays[1] {
		panic(fmt.Sprintf("unexpected first-alive test measurements: %+v", state))
	}
	r.expect(state, 'A')
	r.proxies[2].outage(false)
	state = policyCommand("network", -1)
	if state.Delays[2] > 0 {
		panic("a healthy first-alive path triggered an unrelated scan")
	}
	r.expect(state, 'A')
	state = policyCommand("test", -1)
	if state.Delays[2] <= 0 {
		panic("preferred proxy did not recover")
	}
	r.expect(state, 'A')
}

func testStable(r policyRun, state status) {
	r.expect(state, 'B')
	testTransientMiss(r)
	r.proxies[0].delay.Store(35)
	r.proxies[1].delay.Store(230)
	regionStay(31 * time.Second)
	state = policyCommand("network", -1)
	r.expect(state, 'B')
	state = policyCommand("test", -1)
	if state.Delays[0] <= 0 || state.Delays[0] >= state.Delays[1] {
		panic(fmt.Sprintf("stable test failed to reverse the latency order: %+v", state))
	}
	r.expect(state, 'B')
	r.proxies[1].outage(true)
	r.expect(policyCommand("network", -1), 'A')
}

// The active proxy rejects probes briefly, but recovers before a confirmation
// attempt. Neither the first miss nor a rival's faster reply may move traffic.
func testTransientMiss(r policyRun) {
	r.proxies[1].outage(true)
	defer r.proxies[1].outage(false)
	command(`{"op":"network"}`)
	time.Sleep(350 * time.Millisecond)
	if snapshot := command(`{"op":"status"}`); !snapshot.Testing || snapshot.Active != 1 {
		panic(fmt.Sprintf("first miss displaced a working %s selection: %+v", r.mode, snapshot))
	}
	r.proxies[1].outage(false)
	state := policyWait()
	if state.Delays[1] <= 0 {
		panic("the selected member was not retested")
	}
	r.expect(state, 'B')
}

func testLowest(r policyRun, state status) {
	r.expect(state, 'B')
	events, restore := watchSwitches(active.nodes)
	defer restore()
	testTransientMiss(r)
	r.proxies[0].delay.Store(35)
	r.proxies[1].delay.Store(230)
	regionStay(31 * time.Second)
	state = policyCommand("network", 2)
	r.expect(state, 'B')
	active.nodes.mu.Lock()
	active.nodes.probeReadyLocked(triggerSchedule)
	active.nodes.mu.Unlock()
	state = policyWait()
	if state.Delays[0] <= 0 || state.Delays[0] >= state.Delays[1] {
		panic("lowest test failed to reverse the latency order")
	}
	r.expect(state, 'B')
	if len(events) != 0 {
		panic("an unconfirmed miss or held selection was reported as a switch")
	}
	// A confirmed failure must override the stay and the switch threshold.
	r.proxies[1].outage(true)
	r.expect(policyCommand("network", -1), 'A')
	requireSwitch(events, switchRecord{from: 2, to: 1, trigger: triggerNetwork, reason: reasonRetryFailed})
	policyCommand("select", 2)
	requireSwitch(events, switchRecord{from: 1, to: 3, trigger: triggerManual})
	policyCommand("rollback", -1)
	requireSwitch(events, switchRecord{from: 3, to: 1, trigger: triggerRollback})
}

func testRejoin(r policyRun, state status) {
	r.expect(state, 'B')
	regionStay(31 * time.Second)
	r.proxies[0].delay.Store(10)
	r.proxies[1].delay.Store(200)
	for reason := 1; reason <= 5; reason++ {
		next := policyCommand("network", reason)
		if next.Delays[0] != state.Delays[0] || next.Delays[1] < 150 || next.Delays[2] != state.Delays[2] {
			panic("healthy exit was not rechecked in isolation")
		}
		r.expect(next, 'B')
	}
	// A is fastest, but C shares the previous region. A stale success
	// on B must not be resurrected when the whole access network is down.
	r.proxies[1].outage(true)
	r.expect(policyCommand("network", 5), 'C')
	r.proxies[0].outage(true)
	r.proxies[2].outage(true)
	next := policyCommand("network", 3)
	if next.Active != 2 || next.Selected != -1 || next.Delays[2] >= 0 {
		panic("access outage lost the last route")
	}
	r.proxies[2].outage(false)
	r.proxies[0].outage(false)
	active.nodes.mu.Lock()
	active.nodes.probeReadyLocked(triggerSchedule)
	active.nodes.mu.Unlock()
	r.expect(policyWait(), 'C')
	r.proxies[2].outage(true)
	r.expect(policyCommand("network", 1), 'A')
}

func testKeepRecovery(r policyRun, state status) {
	r.expect(state, 'B')
	if active.nodes.keep == nil {
		panic("recovery fixture must exercise Keep Top")
	}
	regionStay(31 * time.Second)
	r.proxies[0].delay.Store(5)
	r.proxies[1].delay.Store(210)
	r.expect(policyCommand("network", 2), 'B')
	r.proxies[1].outage(true)
	r.expect(policyCommand("network", 5), 'C')
}

func testLateRejoin(r policyRun, state status) {
	r.expect(state, 'B')
	r.proxies[1].outage(true)
	r.proxies[0].delay.Store(700)
	r.proxies[2].delay.Store(600)
	command(`{"op":"network","index":3}`)
	waitHealth("standby checks", func() bool {
		s := command(`{"op":"status"}`)
		return s.Testing && s.Delays[1] == -1 && s.Delays[0] == -2
	})
	r.proxies[1].outage(false)
	r.expect(policyWait(), 'B')
}

func testFixedFirst(r policyRun, state status) {
	r.expect(state, 'C')
	r.proxies[2].outage(true)
	state = policyCommand("network", -1)
	if state.Active != 2 || state.Selected != -1 || state.Distributed {
		panic(fmt.Sprintf("fixed first moved to another proxy: %+v", state))
	}
	// Depending on the timing of the upstream FIN, the TUN can refuse the
	// handshake or close an already accepted connection. Neither is a timeout.
	conn, err := tryPolicyDial(r.client, 2)
	if err == nil {
		defer conn.Close()
		expectDisconnected(conn)
	} else if !errors.Is(err, syscall.ECONNREFUSED) && !errors.Is(err, syscall.ECONNRESET) &&
		!strings.HasSuffix(err.Error(), "connection refused") {
		panic(err)
	}
	policyCommand("select", 1)
	state = command(`{"op":"select","index":-1}`)
	if state.Code != unreachable || state.Selected != 1 || policyDialID(r.client, 2) != 'B' {
		panic(fmt.Sprintf("unavailable fixed first displaced the manual node: %+v", state))
	}
	r.proxies[2].outage(false)
	r.expect(policyCommand("select", -1), 'C')
}

func expectDistribution(state status) {
	if state.Selected != -1 || state.Active != -1 || !state.Distributed {
		panic(fmt.Sprintf("per-flow selection reported a single active proxy: %+v", state))
	}
}

func expectRecent(index int) {
	state := command(`{"op":"status"}`)
	expectDistribution(state)
	if state.Recent != index {
		panic(fmt.Sprintf("expected recent member %d, got %+v", index, state))
	}
	expectCardMember("cardStatus", state)
}

func expectCardMember(op string, full status) {
	reply := command(`{"op":"` + op + `","index":-1}`)
	payload, err := json.Marshal(reply)
	i := full.Active
	if full.Distributed {
		i = full.Recent
	}
	delay := 0
	if i >= 0 {
		delay = max(0, full.Delays[i])
	}
	if err != nil || len(payload) > 192 || reply.Code != full.Code || reply.Active != full.Active ||
		reply.Selected != full.Selected || reply.Distributed != full.Distributed || reply.Recent != full.Recent ||
		reply.Delay != delay || len(reply.Usage)+len(reply.Delays)+len(reply.Uploads)+len(reply.Downloads) != 0 {
		panic(fmt.Sprintf("%s differs from the node page or returned a table, size=%d", op, len(payload)))
	}
}

func cardStatusTests() {
	c := newController(settings{}, 4096)
	c.engine = &proxySet{balance: &autoOutbound{lastMember: 4096}}
	c.state.Active, c.state.Delays[4095] = 4095, 84
	c.state.Observed = []string{"private"}
	c.state.Usage = make([]int64, 4096)
	q := request{Op: "cardStatus", Index: -1}
	read := func() status { return c.execute(q) }
	if s := read(); s.Code != ok || s.Active != 4095 || s.Delay != 84 || len(s.Delays)+len(s.Usage)+len(s.Observed) > 0 {
		panic("large profile did not return a scalar card status")
	}
	c.state.Distributed = true
	c.state.Delays[4095] = -1
	if s := read(); s.Active != -1 || s.Recent != -1 || s.Delay != 0 || c.state.Active != 4095 {
		panic("card exposed a failed recent member or mutated the controller")
	}
	c.regionBlocked = true
	if read().Code != regionUnavailable {
		panic("card reported a disallowed region")
	}
	c.closed = true
	if read().Code != notConnected {
		panic("card reported a closed controller")
	}
}

func (r policyRun) rotation() {
	var ids [6]byte
	for i := range ids {
		ids[i] = policyDialID(r.client, 2)
		expectRecent(int(ids[i] - 'A'))
	}
	// No assumption about the first slot or which member has the lowest ping.
	if string(ids[:3]) != string(ids[3:]) || ids[0] == ids[1] || ids[1] == ids[2] || ids[0] == ids[2] {
		panic(fmt.Sprintf("round-robin did not rotate three actual TCP flows: %q", ids))
	}
}

func testRotation(r policyRun, state status) {
	expectDistribution(state)
	expectRecent(-1) // a completed health scan has not assigned any user traffic
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	internal, err := active.proxies.selector.DialContext(ctx, "tcp", M.ParseSocksaddr("192.0.2.2:8080"))
	if err != nil {
		panic(err)
	}
	internal.Close()
	expectRecent(-1) // a direct dial through the same group, e.g. DoH
	for _, host := range []string{"CP.Cloudflare.Com.", "www.gstatic.com"} {
		check := adapter.InboundContext{Inbound: "vpn", Domain: host, Destination: M.ParseSocksaddr("192.0.2.2:443")}
		if _, err := active.proxies.balance.pick(&check, "tcp", check.Destination, true); err != nil {
			panic(err)
		}
		expectRecent(-1)
	}
	before := active.stats.answered.Load()
	r.rotation()
	if active.stats.answered.Load() <= before {
		panic("distributed TCP replies missing from dial observations")
	}
	auto := policyDial(r.client, 2)
	defer auto.Close()
	original := policyEcho(auto)
	if original == 0 {
		panic("missing initial distributed TCP flow")
	}
	index := (int(original-'A') + 1) % 3
	manual := byte('A' + index)
	state = policyCommand("select", index)
	if state.Selected != index || state.Active != index || state.Distributed || state.Recent != -1 || policyEcho(auto) != original {
		panic(fmt.Sprintf("manual override changed a previous flow or kept distributing: %+v", state))
	}
	pinned := policyDial(r.client, 2)
	defer pinned.Close()
	if policyEcho(pinned) != manual || policyDialID(r.client, 7) != manual {
		panic("new flows ignored manual choice")
	}
	expectDistribution(policyCommand("select", -1))
	expectRecent(-1)
	r.rotation()
	if policyEcho(auto) != original || policyEcho(pinned) != manual {
		panic("return to automatic selection interrupted an established TCP stream")
	}
	policyCommand("select", index)
	expectDistribution(policyCommand("rollback", -1))
	expectRecent(-1)
	r.rotation()
	r.proxies[1].outage(true)
	state = policyCommand("network", -1)
	expectRecent(-1)
	if state.Delays[1] >= 0 {
		panic("round-robin failed outlet not reported")
	}
	prev := byte(0)
	for i := 0; i < 6; i++ {
		next := policyDialID(r.client, 2)
		expectRecent(int(next - 'A'))
		if next == 'B' || next == prev {
			panic("round-robin did not skip the disconnected proxy")
		}
		prev = next
	}
}

func testAffinity(r policyRun, state status) {
	expectDistribution(state)
	// Independent TCP connections with changing source ports and interleaved destinations.
	// Assert affinity, not an exact hash function, RNG seed or equal traffic share.
	ids := make(map[byte]byte)
	used := make(map[byte]bool)
	for dst := byte(2); dst < 34; dst++ {
		id := policyDialID(r.client, dst)
		ids[dst], used[id] = id, true
	}
	if len(used) < 2 || len(used) > 3 || used['D'] {
		panic(fmt.Sprintf("%s failed to spread over the available pool: %v", r.strategy, used))
	}
	for dst := byte(33); dst > 1; dst-- {
		if next := policyDialID(r.client, dst); next != ids[dst] {
			panic(fmt.Sprintf("%s changed target %d from %c to %c", r.strategy, dst, ids[dst], next))
		}
	}
	down := ids[2]
	expectRecent(int(down - 'A'))
	r.proxies[int(down-'A')].outage(true)
	policyCommand("test", int(down-'A'))
	expectRecent(-1)
	state = policyCommand("network", -1)
	replacement := policyDialID(r.client, 2)
	expectRecent(int(replacement - 'A'))
	if state.Delays[int(down-'A')] >= 0 || replacement == down {
		panic(fmt.Sprintf("%s kept a failed target binding", r.strategy))
	}
	if r.strategy == "" {
		// Only the failed pool slot is refilled. The original spare D was
		// deliberately slow enough never to displace a healthy member.
		for dst, prior := range ids {
			if prior == down {
				prior = 'D'
			}
			if got := policyDialID(r.client, dst); got != prior {
				panic(fmt.Sprintf("pool refill moved target %d: got %c, want %c", dst, got, prior))
			}
		}
	}
}

// The real loopback timings cannot assign a reproducible amount of jitter.
// Verify the ranking inputs separately from the end-to-end TCP checks.
func policyScores() {
	for _, tc := range []struct{ alias, want string }{
		{"roundRobin", "round-robin"}, {"consistentHashing", "consistent-hashing"},
		{"stickySessions", "sticky-sessions"}, {"leastPing", "lowest-delay"}, {"firstAlive", "first-alive"},
	} {
		options, valid := readSettings(fmt.Sprintf(`{"autoMode":"balance","balancerStrategy":%q}`, tc.alias))
		if !valid || options.AutoMode != "spread" || options.BalancerStrategy != tc.want {
			panic("strategy alias not normalized: " + tc.alias)
		}
	}
	if _, valid := readSettings(`{"autoMode":"spread","balancerStrategy":"unknown"}`); valid {
		panic("unknown load balancing strategy accepted")
	}
	for _, tc := range []struct {
		mode string
		want int
	}{{"lowest", 60}, {"gaming", 110}, {"streaming", 85}} {
		s, valid := readSettings(fmt.Sprintf(`{"autoMode":%q}`, tc.mode))
		if !valid {
			panic("auto mode rejected: " + tc.mode)
		}
		history := s.scoreHistory([]int{60, 100}, []int{25, 0}, nil)
		if history[nodeTag(0)] == nil || history[nodeTag(1)] == nil ||
			int(history[nodeTag(0)].Delay) != tc.want || history[nodeTag(1)].Delay != 100 {
			panic("unexpected jitter score for " + tc.mode)
		}
	}
	fmt.Fprintln(output, "Fixed latency/jitter samples distinguished lowest, gaming and streaming weights")
}

func policyTests() {
	policyScores()
	cardStatusTests()
	s, valid := readSettings("{}")
	c := newController(s, 2)
	if !valid || s.ToleranceMs != 30 || c.fasterLocked(100, 70) || !c.fasterLocked(100, 69) ||
		c.fasterLocked(400, 320) || !c.fasterLocked(400, 319) {
		panic("lowest must beat both 30 ms and 20 percent, strictly")
	}
	c.settings.ToleranceMs = 100
	c.autoSwitchedAt = time.Now().Add(-31 * time.Second)
	if c.fasterLocked(300, 200) || !c.fasterLocked(300, 199) {
		panic("lowest did not honor a custom threshold after the stay")
	}
	target := httptest.NewTLSServer(http.HandlerFunc(testHTTP))
	defer target.Close()
	ranked := []int{145, 35, 245}
	regionTests(target.URL)
	healthTests(target.URL, ranked)
	withPolicy(target.URL, "lowest", "", false, ranked, testLowest)
	withPolicy(target.URL, "lowest", "", false, ranked, testRejoin,
		fields{"keepTop": fields{"count": 0, "regions": []string{"DE", "JP", "JP"}}})
	withPolicy(target.URL, "lowest", "", false, ranked, testLateRejoin)
	withPolicy(target.URL, "lowest", "", false, []int{145, 35, 245, 175, 190, 160, 215}, testKeepRecovery,
		fields{"keepTop": fields{"count": 5, "quick": true, "regions": []string{"DE", "JP", "JP", "US", "SG", "FR", "UK"}}})
	fmt.Fprintln(output, "Current path first: roaming, late rejoin, all down without callback, Keep Top 5 and same-country replacement passed")
	for _, mode := range []string{"gaming", "streaming"} {
		withPolicy(target.URL, mode, "", false, ranked, func(r policyRun, state status) { r.expect(state, 'B') })
	}
	withPolicy(target.URL, "first", "", false, ranked, func(r policyRun, state status) { r.expect(state, 'A') })
	withPolicy(target.URL, "first", "", true, ranked, testFixedFirst)
	withPolicy(target.URL, "first-alive", "", true, ranked, testPriority)
	withPolicy(target.URL, "stable", "", false, ranked, testStable)
	fmt.Fprintln(output, "Lowest and stable: active probe retry, failover, 30 second stay and switch thresholds passed")
	withPolicy(target.URL, "spread", "lowest-delay", false, ranked, func(r policyRun, state status) { r.expect(state, 'B') })
	withPolicy(target.URL, "spread", "first-alive", true, ranked, func(r policyRun, state status) { r.expect(state, 'C') })
	fmt.Fprintln(output, "TUN minimum latency, gaming and streaming selections, fixed first, preferred and stable failover passed")
	even := []int{95, 105, 115}
	withPolicy(target.URL, "spread", "", false, []int{35}, func(r policyRun, state status) { r.expect(state, 'A') })
	withPolicy(target.URL, "spread", "round-robin", false, even, testRotation)
	for _, strategy := range []string{"", "consistent-hashing", "sticky-sessions"} {
		timings := even
		if strategy == "" {
			timings = []int{95, 105, 115, 480}
		}
		withPolicy(target.URL, "spread", strategy, false, timings, testAffinity)
	}
	fmt.Fprintln(output, "TUN round-robin, manual override and return, 32-target affinity and disconnected proxy eviction passed")
}
