package main

import (
	"context"
	"fmt"
	"io"
	"time"
)

func waitHealth(reason string, check func() bool) {
	until := time.Now().Add(4 * time.Second)
	for !check() {
		if time.Now().After(until) {
			panic("health timeout: " + reason)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func failSites(r policyRun, sites ...byte) {
	for _, site := range sites {
		before := active.stats.failures.Load()
		c := policyDial(r.client, site)
		if policyEcho(c) != 0 {
			panic("fixture expected an unanswered tunnel")
		}
		_ = c.Close()
		waitHealth("TUN observer", func() bool { return active.stats.failures.Load() > before })
	}
}

func testHealthFailure(r policyRun, initial status) {
	r.expect(initial, 'B')
	// A handoff must retain eligible peers for the upstream comparison,
	// even when we just measured the healthy active path in isolation.
	r.expect(policyCommand("network", 2), 'B')
	events, restore := watchSwitches(active.nodes)
	defer restore()
	held := policyDial(r.client, 9)
	defer held.Close()
	if policyEcho(held) != 'B' {
		panic("failed to establish active tunnel")
	}
	waitHealth("connection carrier", func() bool { return active.proxies.carries(nodeTag(1)) })
	r.proxies[1].pingOnly.Store(true)
	failSites(r, 10, 10, 10, 11, 12, 13)
	// Even many failures of private destinations cannot trigger a comparison.
	for i := range 10 {
		active.stats.ObserveDial(nodeTag(1), fmt.Sprintf("192.168.1.%d", i), io.EOF)
		active.stats.ObserveDial(nodeTag(1), fmt.Sprintf("cancel-%d.invalid", i), context.Canceled)
	}
	if policyEcho(held) != 'B' || len(events) > 0 {
		panic("tentative failure displaced a working flow")
	}
	r.proxies[1].pingOnly.Store(false)
	policyDialID(r.client, 8) // first answer resets the failure window
	r.proxies[1].pingOnly.Store(true)
	failSites(r, 14, 15, 16, 17)
	if r.proxies[1].proofs.Load() != 0 {
		panic("repeated sites or cancelled connections counted as distinct failures")
	}
	failSites(r, 18)
	waitHealth("business failover", func() bool { return command(`{"op":"status"}`).Active == 0 })
	requireSwitch(events, switchRecord{from: 2, to: 1, trigger: triggerHealth})
	if r.proxies[1].proofs.Load() == 0 || r.proxies[0].proofs.Load()+r.proxies[2].proofs.Load() == 0 {
		panic("proof skipped")
	}
	expectDisconnected(held)
	r.expect(command(`{"op":"status"}`), 'A')
	active.stats.health.Load().Wait()
	before := r.proxies[1].proofs.Load()
	alternatives := r.proxies[0].proofs.Load() + r.proxies[2].proofs.Load()
	r.proxies[1].waitProof.Store(true)
	if state := command(`{"op":"test","index":1}`); state.Code != ok {
		panic("cannot begin retesting known failed sites")
	}
	waitHealth("TLS proof started", func() bool { return r.proxies[1].proofs.Load() > before })
	policyCommand("cancel", -1)
	active.nodes.wg.Wait()
	active.stats.health.Load().Wait()
	r.proxies[1].waitProof.Store(false)
	if r.proxies[0].proofs.Load()+r.proxies[2].proofs.Load() != alternatives {
		panic("cancelled recheck crossed to another proxy")
	}
	if state := policyCommand("test", 1); state.Delays[1] != -1 {
		panic("only a ping revived a broken tunnel")
	}
	r.proxies[1].pingOnly.Store(false)
	if state := policyCommand("test", 1); state.Delays[1] <= 0 {
		panic("a healed tunnel did not recover")
	}
}

func testHealthInconclusive(r policyRun, initial status) {
	r.expect(initial, 'B')
	for _, p := range r.proxies {
		p.pingOnly.Store(true)
	}
	for i := range 5 {
		active.stats.ObserveLookupFailure(selectedTag, fmt.Sprintf("192.0.2.%d", i+25), io.EOF)
	}
	waitHealth("DNS comparison", func() bool { return r.proxies[0].proofs.Load() > 0 && r.proxies[2].proofs.Load() > 0 })
	state := policyCommand("test", 1) // joins the in-progress priority result
	if state.Active != 1 || state.Delays[1] <= 0 {
		panic("an outage common to all nodes changed the selection")
	}
	seen := r.proxies[1].proofs.Load()
	for i := range 5 {
		active.stats.ObserveLookupFailure(selectedTag, fmt.Sprintf("192.0.2.%d", i+38), io.EOF)
	}
	time.Sleep(time.Second / 4)
	if r.proxies[1].proofs.Load() != seen {
		panic("30s cooldown ignored")
	}
	for _, p := range r.proxies {
		p.pingOnly.Store(false)
	}
	policyCommand("select", 1)
	if active.stats.health.Load() != nil {
		panic("manual selection left comparison traffic enabled")
	}
	active.stats.ObserveDial(nodeTag(1), "192.0.2.77", io.EOF)
	policyCommand("select", -1)
	if active.stats.health.Load() == nil {
		panic("automatic mode did not start observation")
	}
	if current := command(`{"op":"status"}`); current.Active != 1 {
		panic("manual-to-auto handoff lost the working member")
	}
	r.proxies[1].pingOnly.Store(true)
	for i := range 5 {
		active.stats.ObserveLookupFailure(selectedTag, fmt.Sprintf("192.0.2.%d", i+65), io.EOF)
	}
	waitHealth("immediate monitoring after manual-to-auto", func() bool {
		return command(`{"op":"status"}`).Active == 0
	})
}

func testHealthScope(r policyRun, initial status) {
	r.expect(initial, 'B')
	c := active.nodes
	prior := active.stats.health.Load()
	// The actual route could have come from either pool. C is in both,
	// A is not permitted by the narrow one. Restrict the comparison even
	// though A is the faster of those two otherwise usable alternatives.
	c.mu.Lock()
	c.engine.rulePools = map[string]*rulePool{
		"wide":   {ordinal: 0, members: []int{0, 1, 2}},
		"narrow": {ordinal: 127, members: []int{1, 2}},
	}
	c.resetHealthLocked()
	c.seedHealthLocked()
	c.mu.Unlock()
	c.healthResult(prior, 1, -1)
	r.expect(command(`{"op":"status"}`), 'B')
	r.proxies[1].pingOnly.Store(true)
	failSites(r, 70, 71, 72, 73, 74)
	waitHealth("rule-scoped proof", func() bool { return r.proxies[2].proofs.Load() > 0 })
	waitHealth("rule-scoped recovery", func() bool { return command(`{"op":"status"}`).Active == 0 })
	if r.proxies[0].proofs.Load() != 0 {
		panic("a failed site was replayed through a node outside its routing scope")
	}
}

func testPinnedHealth(r policyRun, initial status) {
	if r.mode == "lowest" {
		initial = policyCommand("select", 0)
	}
	h := active.stats.health.Load()
	if h == nil || initial.Active != 0 || policyDialID(r.client, 2) != 'A' || policyDialID(r.client, 133) != 'B' {
		panic(fmt.Sprintf("independent auto rule not ready: %s %+v", r.mode, initial))
	}
	if _, observed := h.indices[nodeTag(0)]; observed {
		panic("pinned transport observed as an automatic rule member")
	}
	for i := range 5 {
		active.stats.ObserveDial(nodeTag(0), fmt.Sprintf("192.0.2.%d", i+104), io.EOF)
	}
	r.proxies[1].pingOnly.Store(true)
	failSites(r, 150, 151, 152, 153, 154)
	waitHealth("rule failure", func() bool { return command(`{"op":"status"}`).Delays[1] == -1 })
	if r.proxies[2].proofs.Load() == 0 || r.proxies[0].proofs.Load() != 0 || command(`{"op":"status"}`).Active != 0 || policyDialID(r.client, 2) != 'A' || policyDialID(r.client, 155) == 'B' {
		panic("independent rule touched pinned member or failed to switch")
	}
}

type proofCounter struct{ compared int }

func (p *proofCounter) Error() string {
	p.compared++
	return "count threshold crossings"
}

func testNoHealthPeer(r policyRun, initial status) {
	r.expect(initial, 'A')
	h := active.stats.health.Load()
	// The upstream check formats the last error only at the threshold,
	// before ranking the comparison candidates. This has no eligible peer.
	counter := &proofCounter{}
	for i := range 2048 {
		h.Observe(nodeTag(0), fmt.Sprintf("site-%d.invalid", i), counter, false)
	}
	if counter.compared != 1 {
		panic(fmt.Sprintf("no peer: %d comparisons for one failure window", counter.compared))
	}
	h.Observe(nodeTag(0), "success.invalid", nil, false)
	for i := range 5 {
		h.Observe(nodeTag(0), fmt.Sprintf("more-%d.invalid", i), counter, false)
	}
	if counter.compared != 2 || command(`{"op":"status"}`).Active != 0 {
		panic("unanswered comparison window did not reset on success")
	}
}

func healthTests(target string, ranked []int) {
	for _, host := range []string{"localhost", "intranet", "10.1.2.3", "fd00::1", "fe80::1", "::ffff:127.0.0.1", "100.64.0.45", "198.18.1.8", "printer.local", "router.lan", "server.home.arpa", "user:password@private.invalid"} {
		if publicHealthHost(host) {
			panic("local or invalid target accepted for business proof")
		}
	}
	withPolicy(target, "lowest", "", false, ranked[:1], testNoHealthPeer)
	withPolicy(target, "lowest", "", false, ranked, testHealthFailure)
	withPolicy(target, "stable", "", false, ranked, testHealthFailure)
	withPolicy(target, "lowest", "", false, ranked, testHealthInconclusive)
	withPolicy(target, "lowest", "", false, ranked, testHealthScope)
	extra := fields{
		"rules":       []fields{{"id": "sensitive", "outbound": "proxy", "enabled": true, "proxyFilter": "^[ABC]", "ipCidrs": []string{"192.0.2.128/25"}}},
		"ruleChoices": []fields{{"filter": "^[ABC]", "mode": "auto"}},
	}
	withPolicy(target, "first", "", false, ranked, testPinnedHealth, extra)
	withPolicy(target, "lowest", "", false, ranked, testPinnedHealth, extra)
	fmt.Fprintln(output, "Business health: real TUN first answers and silent EOF, site dedup, TLS comparison, DNS, cooldown, failover journal and recovery passed")
}
