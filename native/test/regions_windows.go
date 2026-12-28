package main

import (
	"encoding/json"
	"fmt"
	"net"
	"os"
	"slices"
	"strings"
	"time"
)

// Age only the minimum-stay timestamp. The recorded delays, TUN traffic,
// selector changes and connections below all come from the running core.
func regionStay(elapsed time.Duration) {
	c := active.nodes
	c.mu.Lock()
	c.autoSwitchedAt = time.Now().Add(-elapsed)
	c.mu.Unlock()
}

func regionLowest(r policyRun, initial status) {
	if active.proxies.initial == 1 || active.proxies.initial == 3 {
		panic("an ineligible cached member received the cold-start route")
	}
	r.expect(initial, 'A')
	held := policyDial(r.client, 8)
	defer held.Close()
	if policyEcho(held) != 'A' {
		panic("region test lost its initial TCP flow")
	}
	// B is faster but in DE, D has no country. Only A and C can win.
	r.proxies[0].delay.Store(300)
	r.proxies[2].delay.Store(110)
	regionStay(0)
	r.expect(policyCommand("test", -1), 'A')
	regionStay(31 * time.Second)
	r.expect(policyCommand("test", -1), 'C')
	if policyEcho(held) != 'A' {
		panic("a latency change interrupted a live stream")
	}
	state := policyCommand("select", 1)
	manual := policyDial(r.client, 9)
	defer manual.Close()
	if state.Selected != 1 || state.Active != 1 || policyEcho(manual) != 'B' {
		panic("country restriction leaked into explicit selection")
	}
	r.expect(policyCommand("select", -1), 'C')
	if policyEcho(manual) != 'B' || policyEcho(held) != 'A' {
		panic("returning to region selection broke established flows")
	}
}

func regionPreferred(r policyRun, initial status) {
	r.expect(initial, 'A')
	events, restore := watchSwitches(active.nodes)
	defer restore()
	// JP still has a working member. Faster DE and an even faster unknown
	// destination cannot supplant it in a new round of latency checks.
	r.proxies[0].delay.Store(350)
	r.proxies[1].delay.Store(60)
	r.proxies[2].delay.Store(170)
	r.proxies[3].delay.Store(10)
	regionStay(31 * time.Second)
	r.expect(policyCommand("test", -1), 'C')
	r.proxies[2].outage(true)
	r.expect(policyCommand("network", -1), 'A')
	for len(events) > 0 {
		if e := <-events; e.to != 1 && e.to != 3 {
			panic(fmt.Sprintf("a faster reply briefly moved traffic outside the serving region: %+v", e))
		}
	}
	r.proxies[0].outage(true)
	r.expect(policyCommand("network", -1), 'B')
}

func regionManualReturn(r policyRun, state status) {
	r.expect(state, 'A')
	if selected := policyCommand("select", 2); selected.Selected != 2 || policyDialID(r.client, 12) != 'C' {
		panic("manual JP route unavailable")
	}
	events, restore := watchSwitches(active.nodes)
	defer restore()
	// B replies first. The previous member and A are both in JP, so
	// automatic mode can resume without leaving the current country.
	current := policyCommand("select", -1)
	got := policyDialID(r.client, 13)
	if current.Selected != -1 || (got != 'A' && got != 'C') || current.Active != int(got-'A') {
		panic(fmt.Sprintf("resuming automatic mode lost the preferred region: %c %+v", got, current))
	}
	for len(events) > 0 {
		if e := <-events; e.to == 2 {
			panic("manual to automatic roamed during the latency scan")
		}
	}
	// Conversely, deferring a foreign reply must not lose it when both
	// local routes fail and B is the only working fallback.
	policyCommand("select", 2)
	r.proxies[0].outage(true)
	r.proxies[2].outage(true)
	r.expect(policyCommand("select", -1), 'B')
}

func regionKeepPreferred(r policyRun, state status) {
	r.expect(state, 'A')
	if slices.Contains(state.Sleeping, 0) || !slices.Contains(state.Sleeping, 1) {
		panic(fmt.Sprintf("a faster foreign guest consumed the only local slot: %+v", state))
	}
	r.proxies[0].outage(true)
	r.expect(policyCommand("network", -1), 'B')
}

func regionDistribution(r policyRun, state status) {
	expectDistribution(state)
	if active.proxies.initial != 1 && active.proxies.initial != 2 {
		panic("distributed startup escaped the configured regions")
	}
	ids := make([]byte, 24)
	for i := range ids {
		id := policyDialID(r.client, byte(2+i))
		if id != 'B' && id != 'C' {
			panic(fmt.Sprintf("%s assigned an ineligible member %c", r.strategy, id))
		}
		ids[i] = id
	}
	if !slices.Contains(ids, 'B') || !slices.Contains(ids, 'C') {
		panic("distributed regions collapsed to a single route")
	}
	for i, id := range ids {
		if r.strategy == "round-robin" {
			if i > 0 && ids[i-1] == id {
				panic("round robin did not rotate the two eligible members")
			}
		} else if policyDialID(r.client, byte(2+i)) != id {
			panic("consistent hashing changed a region-filtered destination")
		}
	}
}

func regionKeepTop(r policyRun, state status) {
	r.expect(state, 'B')
	if slices.Contains(state.Sleeping, 1) || !slices.Contains(state.Sleeping, 2) {
		panic(fmt.Sprintf("Keep Top did not reserve its slot for the fastest allowed region: %+v", state))
	}
	// A is pinned to stay awake for explicit use, never an auto candidate.
	r.expect(policyCommand("wake", -1), 'B')
	if policyCommand("select", 0).Selected != 0 || policyDialID(r.client, 12) != 'A' {
		panic("an awake Keep Top guest was unavailable to manual selection")
	}
	r.expect(policyCommand("select", -1), 'B')
}

func regionKnownExit(r policyRun, state status) {
	r.expect(state, 'A')
	// Mimic a completed, consented lookup. Only the exit outranks a
	// label hint. Do not contact an external IP metadata provider.
	if metadataCommand(request{Op: "metadata", Index: 0}).Code != ok {
		panic("cannot attach the metadata cache")
	}
	cache := &active.inspection
	cache.mu.Lock()
	cache.entries = map[int]nodeMeta{
		0: {Index: 0, Exit: nodeAddress{Country: "DE"}, Server: nodeAddress{Country: "JP"}},
		1: {Index: 1, Exit: nodeAddress{Country: "JP"}, Server: nodeAddress{Country: "DE"}},
	}
	cache.mu.Unlock()
	r.expect(policyCommand("test", -1), 'B')
	if member, cc := active.nodes.regionHint(); member != 2 || cc != 0x4a50 {
		panic("recovery hint lost the measured JP exit")
	}
	// The old label on A still says JP. Neither a fallback nor a single
	// TLS comparison may use A after the regional evidence has changed.
	r.proxies[1].pingOnly.Store(true)
	failSites(r, 51, 52, 53, 54, 55)
	waitHealth("regional proof", func() bool { return command(`{"op":"status"}`).Active == 2 })
	r.expect(command(`{"op":"status"}`), 'C')
	if r.proxies[0].proofs.Load() != 0 || r.proxies[2].proofs.Load() == 0 {
		panic("health comparison escaped the latest known exit regions")
	}
	r.proxies[1].pingOnly.Store(false)
	// A handoff invalidates the lookup, but the existing JP exit still
	// works. Only an explicit rerank should pick the faster JP label.
	regionStay(31 * time.Second)
	r.expect(policyCommand("network", -1), 'C')
	r.expect(policyCommand("test", -1), 'A')
}

func regionLostExit(r policyRun, state status) {
	r.expect(state, 'A')
	if metadataCommand(request{Op: "metadata", Index: 0}).Code != ok {
		panic("cannot attach the exit cache for the region block test")
	}
	// The one JP-labelled node is reachable, but its measured exit is DE.
	cache := &active.inspection
	cache.mu.Lock()
	cache.entries = map[int]nodeMeta{0: {Index: 0, Exit: nodeAddress{Country: "DE"}}}
	cache.mu.Unlock()
	command(`{"op":"test","index":-1}`)
	waitHealth("regional block scan", func() bool {
		state = command(`{"op":"status"}`)
		return !state.Testing
	})
	selected := active.proxies.selector.Selected("tcp")
	if state.Code != regionUnavailable || selected == nil || selected.Tag() != regionBlockTag {
		panic(fmt.Sprintf("all exits outside the allowed region must block new flows: %+v", state))
	}
	// A network change clears measured exits. The still-valid label must
	// restore the actual route, even when its member index did not change.
	r.expect(policyCommand("network", -1), 'A')
}

func regionUnavailableTest(target string) {
	p := startPolicyProxy(strings.TrimPrefix(target, "https://"), 'A', 35)
	defer p.outage(true)
	defer p.Close()
	profile, _ := json.Marshal(fields{"outbounds": []fields{{
		"type": "http", "tag": "A", "server": "127.0.0.1", "server_port": p.Addr().(*net.TCPAddr).Port,
	}}})
	cfg := fields{"autoMode": "lowest", "autoRegions": []string{"JP"}, "testUrl": target + "/generate_204", "timeoutMs": 2000}
	for _, region := range []string{"DE", ""} {
		cfg["keepTop"] = fields{"count": 0, "regions": []string{region}}
		options, _ := json.Marshal(cfg)
		s, code := openWithSettings(1, string(profile), autoTag, os.TempDir(), string(options))
		if s != nil {
			s.close()
			panic("unmatched region silently opened another route")
		}
		if code != regionUnavailable {
			panic(fmt.Sprintf("no region match reported code %d", code))
		}
	}
	options, _ := json.Marshal(cfg)
	scan, _ := json.Marshal(request{Op: "test", Index: 0, Content: string(profile), Settings: string(options), Dir: os.TempDir()})
	if start := command(string(scan)); start.Code != ok || !start.Testing {
		panic("automatic regions blocked an offline test request")
	}
	if measured := policyWait(); len(measured.Delays) != 1 || measured.Delays[0] <= 0 {
		panic("offline delay measurement inherited an automatic region filter")
	}
	s, code := openWithSettings(1, string(profile), "A", os.TempDir(), string(options))
	if code != ok {
		panic(fmt.Sprintf("explicit startup was blocked by auto regions: %d", code))
	}
	active = s
	defer func() { active = nil; s.close() }()
	client := policyClient()
	defer client.Close()
	if policyDialID(client, 10) != 'A' {
		panic("explicit startup ignored the chosen exit")
	}
	result := command(`{"op":"select","index":-1}`)
	if result.Code != regionUnavailable || result.Selected != 0 || policyDialID(client, 11) != 'A' {
		panic(fmt.Sprintf("an impossible return to automatic mode lost the pin: %+v", result))
	}
}

func regionTests(target string) {
	if _, valid := readSettings(`{"autoRegions":["Japan"]}`); valid {
		panic("a malformed region limit silently became unrestricted")
	}
	regionUnavailableTest(target)
	labels := fields{"count": 0, "regions": []string{"JP", "DE", "JP", ""}}
	japan := fields{"bestIndex": 1, "autoRegions": []string{"JP"}, "keepTop": labels}
	withPolicy(target, "lowest", "", false, []int{125, 25, 250, 300},
		func(r policyRun, s status) { r.expect(s, 'B') }, fields{"autoRegions": []string{}, "keepTop": labels})
	withPolicy(target, "lowest", "", false, []int{120, 15, 250, 55}, regionLowest, japan)
	withPolicy(target, "lowest", "", false, []int{120, 15, 250, 55}, regionKnownExit, japan)
	withPolicy(target, "lowest", "", false, []int{110, 20}, regionLostExit, fields{
		"autoRegions": []string{"JP"}, "keepTop": fields{"count": 0, "regions": []string{"JP", "DE"}},
	})
	withPolicy(target, "lowest", "", false, []int{15, 140, 250, 300}, regionPreferred, fields{
		"bestIndex": 0, "autoRegions": []string{"JP", "DE"}, "preferSameRegion": true, "keepTop": labels,
	})
	withPolicy(target, "lowest", "", false, []int{135, 15, 260}, regionKeepPreferred, fields{
		"bestIndex": 0, "preferSameRegion": true, "keepTop": fields{"count": 1, "regions": []string{"JP", "DE", "DE"}},
	})
	distributed := fields{"bestIndex": 0, "autoRegions": []string{"JP"}, "keepTop": fields{
		"count": 0, "regions": []string{"DE", "JP", "JP", ""},
	}}
	for _, strategy := range []string{"round-robin", "consistent-hashing"} {
		withPolicy(target, "spread", strategy, false, []int{15, 115, 125, 45}, regionDistribution, distributed)
	}
	withPolicy(target, "spread", "round-robin", false, []int{15, 115, 125, 45}, regionDistribution, fields{
		"bestIndex": 1, "preferSameRegion": true, "keepTop": distributed["keepTop"],
	})
	withPolicy(target, "lowest", "", false, []int{15, 120, 250, 50}, regionKeepTop, fields{
		"autoRegions": []string{"JP"}, "keepTop": fields{
			"count": 1, "regions": []string{"DE", "JP", "JP", ""}, "pinned": []string{"A"},
		},
	})
	withPolicy(target, "lowest", "", false, []int{135, 15, 260}, regionManualReturn, fields{
		"bestIndex": 0, "preferSameRegion": true, "keepTop": fields{"count": 0, "regions": []string{"JP", "DE", "JP"}},
	})
	fmt.Fprintln(output, "Automatic regions: startup, no match, manual pins, live streams, failover, known exits, distribution and Keep Top passed")
}
