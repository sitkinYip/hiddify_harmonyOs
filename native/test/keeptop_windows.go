package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"time"

	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/sagernet/sing-box/option"
)

// The fixture is always run after testController has installed the loopback
// TLS root. No subscription, real network destination or device is needed.
func testKeepTop(dir string, output io.Writer) error {
	if _, valid := readSettings(`{"keepTop":{"count":-9}}`); valid {
		return errors.New("invalid keep count")
	}
	nodes := []option.Outbound{
		{Type: "vless", Tag: "A", Options: &option.VLESSOutboundOptions{}},
		{Type: "http", Tag: "B", Options: &option.HTTPOutboundOptions{}},
		{Type: "trojan", Tag: "C", Options: &option.TrojanOutboundOptions{}},
	}
	keep := keepTopOptions{Count: 1, Tags: []string{"B"}, Protocols: []string{"VLess"}, Transports: []string{"TCP"}, Security: []string{"none"}, Pinned: []string{"A"}}
	plan := keep.plan(nodes, make([]bool, 3))
	if plan.active || !slices.Equal(plan.excluded, []bool{true, false, true}) {
		return errors.New("chosen must supersede kinds and pins")
	}
	keep.Tags = []string{"gone"}
	plan = keep.plan(nodes, make([]bool, 3))
	if plan.active || !slices.Equal(plan.excluded, []bool{false, true, true}) {
		return errors.New("kind fallback failed")
	}
	keep.Security = []string{"reality"}
	plan = keep.plan(nodes, make([]bool, 3))
	if !plan.active || len(plan.tags) != 3 || plan.opts.FirstFoundCount != 4 {
		return errors.New("stale filter did not fall back")
	}
	keep = keepTopOptions{Count: 5, Quick: true, FirstFound: true}
	// Exercise the full supported profile without opening thousands of sockets.
	pool := make([]option.Outbound, maxNodes)
	for i := range pool {
		pool[i] = option.Outbound{Type: "http", Tag: nodeTag(i)}
	}
	plan = keep.plan(pool, make([]bool, len(pool)))
	if len(plan.indices) != len(pool) || plan.opts.FirstFoundCount != 20 || time.Duration(plan.opts.Refresh) != time.Hour {
		return errors.New("core keep defaults")
	}
	state := keepState{plan: plan, history: make([]keepHistory, len(pool))}
	pick := state.newPlan(false, false, false)
	count := 0
	for {
		batch, best, done := pick.Next(time.Now())
		if done {
			if count != 20 || !slices.Equal(best, plan.tags[:5]) {
				return fmt.Errorf("first-found stopped after %d", count)
			}
			break
		}
		for _, tag := range batch {
			count++
			pick.Measured(tag, count)
		}
		if count > len(pool) {
			return errors.New("pick did not terminate")
		}
	}
	// Refuse a batch of timeouts and ensure they never count toward the
	// response budget, even with thousands of candidates still unmeasured.
	pick = state.newPlan(false, false, false)
	count = 0
	for {
		batch, best, done := pick.Next(time.Now())
		if done {
			if count != 27 || len(best) != 5 {
				return fmt.Errorf("timeouts included in first found after %d probes", count)
			}
			break
		}
		if len(batch) == 0 || count+len(batch) > 27 {
			return errors.New("unbounded keep top retry batch")
		}
		for _, tag := range batch {
			count++
			delay := count
			if count <= 7 {
				delay = -1
			}
			pick.Measured(tag, delay)
		}
	}
	fmt.Fprintf(output, "Keep Top: %d candidates, 7 timeouts, 20 responses, stopped at 27 probes\n", len(pool))
	plan.opts.FirstFound = false
	for i := range pool {
		state.note(i, i+1)
	}
	pick = state.newPlan(false, false, false)
	batch, _, _ := pick.Next(time.Now())
	for _, tag := range batch {
		pick.Measured(tag, 1)
	}
	if _, best, done := pick.Next(time.Now()); !done || len(best) != 5 {
		return errors.New("quick did not use earlier pings")
	}
	fill := state.newPlan(true, false, false)
	for _, tag := range plan.tags[:4] {
		fill.Measured(tag, 5)
	}
	batch, _, _ = fill.Next(time.Now())
	if len(batch) == 0 {
		return errors.New("no spare candidates")
	}
	fill.Measured(batch[0], 8)
	if _, best, done := fill.Next(time.Now()); !done || len(best) != 5 {
		return errors.New("missing refill")
	}
	target := httptest.NewTLSServer(http.HandlerFunc(testHTTP))
	defer target.Close()
	host := strings.TrimPrefix(target.URL, "https://")
	var rows []fields
	for i, delay := range []time.Duration{230, 10, 115, 400} {
		listener, err := localProxy(host, 'A'+byte(i), delay*time.Millisecond)
		if err != nil {
			return err
		}
		defer listener.Close()
		rows = append(rows, fields{"type": "http", "tag": string('A' + rune(i)), "server": "127.0.0.1", "server_port": listener.Addr().(*net.TCPAddr).Port})
	}
	body, _ := json.Marshal(fields{"outbounds": rows})
	run := func(opts keepTopOptions, mode string, expect []int, activeIndex int) error {
		raw, _ := json.Marshal(fields{"keepTop": opts, "testUrl": target.URL + "/generate_204", "timeoutMs": 2000, "autoMode": mode, "toleranceMs": 0})
		s, code := openWithSettings(1, string(body), autoTag, dir, string(raw))
		if code != ok {
			return fmt.Errorf("keep-top startup code %d", code)
		}
		active = s
		defer func() { active = nil; s.close() }()
		current, err := awaitResults()
		if err != nil {
			return err
		}
		if !slices.Equal(current.Sleeping, expect) || current.Active != activeIndex {
			return fmt.Errorf("keep-top active %d sleeping %v delays %v", current.Active, current.Sleeping, current.Delays)
		}
		if len(expect) > 0 {
			if r := command(`{"op":"wake","index":0}`); !r.Testing || r.Code != 0 {
				return errors.New("wake failed")
			}
			if r, err := awaitResults(); err != nil || slices.Contains(r.Sleeping, 0) {
				return errors.New("still resting after wake")
			}
			if r := command(`{"op":"wake","index":-1}`); !r.Testing {
				return errors.New("wake-all failed")
			}
			if r, err := awaitResults(); err != nil || len(r.Sleeping) != 0 {
				return errors.New("still resting after wake-all")
			}
		}
		if len(opts.Tags) > 0 {
			if !slices.Equal(current.Excluded, []int{0, 2}) || command(`{"op":"select","index":0}`).Code != missingNode {
				return errors.New("excluded node selectable")
			}
		}
		return nil
	}
	if err := run(keepTopOptions{Count: 1, Pinned: []string{"C"}}, config.DefaultProxyLowest, []int{0, 3}, 1); err != nil {
		return err
	}
	if err := run(keepTopOptions{Count: -2, MaxPing: 310, Countries: []string{"de"}, Regions: []string{"US", "DE", "DE", "DE"}}, config.DefaultProxyLowest, []int{0, 3}, 1); err != nil {
		return err
	}
	if err := run(keepTopOptions{Count: 1, Tags: []string{"B", "D"}}, config.DefaultProxyLowest, nil, 1); err != nil {
		return err
	}
	if err := run(keepTopOptions{Count: -1}, config.DefaultProxyLowest, nil, 1); err != nil {
		return err
	}
	// A test request can precede discovery of the actual candidate set.
	// An excluded index must never be scheduled or fed to the planner.
	raw, _ := json.Marshal(fields{"keepTop": keepTopOptions{Count: 1, Protocols: []string{"http"}},
		"testUrl": target.URL + "/generate_204", "timeoutMs": 1500})
	rows[0]["type"] = "socks"
	body, _ = json.Marshal(fields{"outbounds": rows})
	query, _ := json.Marshal(request{Op: "test", Index: 0, Content: string(body), Dir: dir, Settings: string(raw)})
	if !command(string(query)).Testing {
		return errors.New("offline keep-top unavailable")
	}
	if result, err := awaitResults(); err != nil || !slices.Equal(result.Excluded, []int{0}) || result.Delays[0] != -1 {
		return errors.New("offline unknown membership did not fail safely")
	}
	fmt.Fprintln(output, "Keep Top: core planner, chosen, protocol/transport/security, countries, max ping, first found, quick, refill, pins, single and all wake passed")
	return nil
}
