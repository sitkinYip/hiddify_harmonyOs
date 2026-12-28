// Included by Test-Loopback.ps1 after testController installs the local TLS root.
package main

import (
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
)

func bandwidthTests() {
	for _, tc := range []struct {
		raw  string
		want transferPlan
	}{
		{`{}`, transferPlan{}},
		{`{"uploadBytes":1024,"downloadBytes":4096}`, transferPlan{}},
		{`{"transferCheck":true}`, transferPlan{}},
		{`{"transferCheck":true,"uploadBytes":32768}`, transferPlan{candidates: 4, up: 32768}},
		{`{"autoMode":"speed","uploadBytes":32768}`, transferPlan{candidates: 6, down: 524288, speed: true}},
		{`{"autoMode":"speed","transferCheck":true,"uploadBytes":32768,"downloadBytes":4096}`,
			transferPlan{candidates: 6, up: 32768, down: 524288, speed: true}},
	} {
		s, valid := readSettings(tc.raw)
		if !valid || s.transferPlan() != tc.want {
			panic("invalid automatic transfer policy")
		}
	}
	for _, bad := range []string{`{"autoMode":"bogus"}`, `{"uploadBytes":33}`, `{"downloadBytes":262144}`} {
		if _, valid := readSettings(bad); valid {
			panic("invalid automatic transfer setting accepted")
		}
	}
	delays := []int{50, 1, 2, 3, 4, 5, 6, 7, -1, 0, -2}
	if !slices.Equal(transferCandidates(delays, 0, 6), []int{1, 2, 3, 4, 5, 6, 0}) ||
		!slices.Equal(transferCandidates(delays, 1, 4), []int{1, 2, 3, 4}) ||
		len(transferCandidates(delays, -1, 6)) != 0 {
		panic("automatic transfer candidates unbounded or unavailable")
	}
	for _, tc := range []struct {
		a, b            int
		speed           bool
		tolerance, want int
	}{
		{90, 50, true, 0, 0}, // 100 vs 70: must beat the 30% threshold
		{90, 49, true, 0, 1},
		{90, 49, true, 32, 0},    // absolute tolerance still applies
		{-1, 60, false, 2000, 1}, // stalled path loses even within tolerance
		{0, 60, false, 0, 0},     // rejected endpoint is not a failed path
		{-1, -1, true, 0, 0},     // no successful transfer: fall back to delay
		{90, 1, false, 0, 0},     // ordinary transfer check only filters failures
	} {
		got := chooseTransfer([]int{10, 20}, 0, map[int]transferSample{0: {ms: tc.a}, 1: {ms: tc.b}}, tc.speed, false, tc.tolerance)
		if got != tc.want {
			panic("automatic transfer ranking or fallback failed")
		}
	}
	samples := map[int]transferSample{0: {ms: 300}, 1: {ms: 10}}
	if chooseTransfer([]int{50, 10}, 0, samples, true, true, 0) != 0 {
		panic("a healthy transfer should respect the minimum stay")
	}
	samples[0] = transferSample{ms: -1}
	if chooseTransfer([]int{50, 10}, 0, samples, true, true, 0) != 1 {
		panic("a verified transfer failure must override the minimum stay")
	}
	fmt.Fprintln(output, "Transfer plan defaults, volume limits, threshold and endpoint fallback passed")
	testBandwidthLoopback()
}

func testBandwidthLoopback() {
	var sent, received, downloads, inflight atomic.Int64
	var stalled, overlap atomic.Bool
	waiting := make(chan struct{}, 1)
	release := make(chan struct{})
	target := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/generate_204" {
			w.WriteHeader(204)
			return
		}
		if inflight.Add(1) != 1 {
			overlap.Store(true)
		}
		defer inflight.Add(-1)
		switch r.URL.Path {
		case "/__up":
			if stalled.Load() {
				select {
				case waiting <- struct{}{}:
				default:
				}
				select {
				case <-release:
				case <-r.Context().Done():
				}
				return
			}
			n, err := io.Copy(io.Discard, r.Body)
			if err != nil || n != 32768 {
				w.WriteHeader(400)
				return
			}
			sent.Add(n)
			w.WriteHeader(204)
		case "/__down":
			if r.URL.Query().Get("bytes") != "524288" {
				w.WriteHeader(400)
				return
			}
			// Speed mode is serial, lowest ping first. Give the first
			// proxy a slow download but keep its latency test fast.
			if downloads.Add(1) == 1 {
				time.Sleep(time.Second)
			} else {
				// Loopback can deliver the whole response inside a Windows
				// clock tick. Give the fast path a measurable duration too.
				time.Sleep(20 * time.Millisecond)
			}
			n, _ := w.Write(make([]byte, 524288))
			received.Add(int64(n))
		default:
			w.WriteHeader(404)
		}
	}))
	defer target.Close()
	defer close(release)
	host := strings.TrimPrefix(target.URL, "https://")
	a, err := localProxy(host, 'A', 0)
	if err != nil {
		panic(err)
	}
	defer a.Close()
	b, err := localProxy(host, 'B', 160*time.Millisecond)
	if err != nil {
		panic(err)
	}
	defer b.Close()
	profile := fmt.Sprintf(`{"outbounds":[
	{"type":"http","tag":"a","server":"127.0.0.1","server_port":%d},
	{"type":"http","tag":"b","server":"127.0.0.1","server_port":%d}]}`,
		a.Addr().(*net.TCPAddr).Port, b.Addr().(*net.TCPAddr).Port)
	raw := fmt.Sprintf(`{"autoMode":"speed","testUrl":"%s/generate_204","transferCheck":true,"uploadBytes":32768}`, target.URL)
	s, code := openWithSettings(1, profile, "a", os.TempDir(), raw)
	if code != ok {
		panic(fmt.Sprintf("bandwidth test startup code %d", code))
	}
	active = s
	defer func() { active = nil; s.close() }()
	// No command or setting accepts this override. Production uses the
	// upstream endpoint; the host test stays entirely on loopback.
	s.nodes.transferURL = target.URL
	if !command(`{"op":"test"}`).Testing {
		panic("manual latency scan not started")
	}
	if _, err := awaitResults(); err != nil || downloads.Load() != 0 || sent.Load() != 0 {
		panic("manual latency scan consumed automatic transfer traffic")
	}
	if selected := command(`{"op":"select","index":-1}`); selected.Code != 0 || selected.Selected != -1 {
		panic("failed to enable auto selection")
	}
	state, err := awaitResults()
	if err != nil || state.Active != 1 || state.Delays[0] >= state.Delays[1] ||
		state.Downloads[0] <= 0 || state.Downloads[0] >= state.Downloads[1] || state.Uploads[0] <= 0 || state.Uploads[1] <= 0 ||
		received.Load() != 2*524288 || sent.Load() != 2*32768 || overlap.Load() {
		panic(fmt.Sprintf("automatic bandwidth selection failed %+v", state))
	}
	client := policyClient()
	defer client.Close()
	if got := policyDialID(client, 2); got != 'B' {
		panic(fmt.Sprintf("speed winner did not carry a fresh TUN connection: %c", got))
	}
	command(`{"op":"network"}`)
	next, err := awaitResults()
	if err != nil || next.Active != 1 || downloads.Load() != 2 || sent.Load() != 2*32768 {
		panic("network update repeated a paid batch or displaced a healthy choice")
	}
	stalled.Store(true)
	s.nodes.mu.Lock()
	s.nodes.nextTransfer = time.Time{}
	s.nodes.beginLocked("auto", -1)
	s.nodes.mu.Unlock()
	select {
	case <-waiting:
	case <-time.After(4 * time.Second):
		panic("automatic cycle did not resume")
	}
	stopped := command(`{"op":"cancel"}`)
	if stopped.Testing || !slices.Equal(stopped.Uploads, state.Uploads) || !slices.Equal(stopped.Downloads, state.Downloads) {
		panic("cancelling an automatic transfer did not restore stable measurements")
	}
	fmt.Fprintln(output, "Serial bidirectional HTTPS, selected bandwidth winner, handoff cooldown and cancellation passed")
}
