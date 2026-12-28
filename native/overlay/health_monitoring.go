// Compiled in the pinned sing-box monitoring package by Core-Overlay.ps1.
// Reuse v6.2.1's ObserveDial, failure window, executeTask and proof by
// comparison. Starting the entire service would run two periodic scans and
// request IP metadata as a side effect of routine health checks.
package monitoring

import (
	"context"
	"errors"
	"sync"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/urltest"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
)

type HarmonyHealth struct {
	m       *OutboundMonitoring
	allowed func(string, string) bool
	result  func(string, int)
	pending sync.Map // member tag -> completion of a priority check
	gate    sync.Mutex
	workers sync.WaitGroup
}

// The platform controller owns the group. Only connectionCarrier is needed
// here, so that asksAgain uses the member assigned to each live connection.
type harmonyCarrier struct {
	adapter.Outbound
	carries func(string) bool
}

func (g harmonyCarrier) CarriesConnections(tag string) bool { return g.carries(tag) }

func NewHarmonyHealth(members []adapter.Outbound, selector adapter.Outbound, link string, timeout time.Duration,
	carries func(string) bool, allowed func(string, string) bool, result func(string, int)) *HarmonyHealth {
	ctx, cancel := context.WithCancel(context.Background())
	m := &OutboundMonitoring{ctx: ctx, cancel: cancel, started: true, logger: log.NewNOPFactory().Logger(),
		history: urltest.NewHistoryStorage(), urlTestTimeout: timeout}
	h := &HarmonyHealth{m: m, result: result, allowed: allowed}
	m.harmony = h
	m.urls.Store(&[]string{link})
	// All zero options select the pinned failureCheckOf defaults (5/30s/30s).
	m.storeSchedule(option.MonitoringOptions{FailureCheck: &option.FailureCheckOptions{}})
	r := newMonitoringRegistry()
	group := selector.Tag()
	r.groups[group] = &groupState{tag: group}
	r.outbounds[group] = &outboundState{outbound: harmonyCarrier{selector, carries}}
	for _, out := range members {
		if out != nil {
			r.outbounds[out.Tag()] = &outboundState{outbound: out, dependencies: out.Dependencies(), groupTags: []string{group}}
		}
	}
	m.registry.Store(r)
	return h
}

// No lazy member is loaded or unloaded here. The host Keep Top planner
// alone owns that lifecycle; parked members cannot be comparison targets.
func (h *HarmonyHealth) SetActive(active map[string]struct{}) {
	h.m.active.Store(&active)
	h.m.parkLazy.Store(true)
}

func (h *HarmonyHealth) Seed(tag string, delay int) {
	if s := h.m.getState(tag); s != nil && delay > 0 && delay < int(TimeoutDelay) {
		s.mu.Lock()
		if s.history.Delay == 0 && !s.testing && !s.priorityQueued {
			s.history = adapter.URLTestHistory{Time: time.Now(), Delay: uint16(delay)}
		}
		s.mu.Unlock()
	}
}

func (h *HarmonyHealth) Observe(tag, host string, err error, lookup bool) {
	s := h.m.getState(tag)
	if h.m.ctx.Err() != nil || s == nil || h.m.Parked(tag) {
		return
	}
	// During an outage do not build and rank the whole subscription on
	// every new failed socket. Answers still clear the failure window.
	if err != nil {
		s.mu.Lock()
		cooling := time.Since(s.failureChecked) < h.m.failureCheck.Load().minInterval
		s.mu.Unlock()
		if cooling {
			return
		}
	}
	if lookup {
		h.m.ObserveLookupFailure(tag, host, err)
	} else {
		h.m.ObserveDial(tag, host, err)
	}
}

// Called only by a tracked parent, before launching its child. The
// upstream instance used for unrelated box services has no Harmony hook.
func (h *HarmonyHealth) childStarted() {
	if h != nil {
		h.workers.Add(1)
	}
}

func (h *HarmonyHealth) childDone() {
	if h != nil {
		h.workers.Done()
	}
}

// Called inside enqueueTask with the outbound state locked. A retry for
// a not-yet-ready detour keeps its first result channel and waiter.
func (h *HarmonyHealth) dispatch(task *testTask) bool {
	h.gate.Lock()
	defer h.gate.Unlock()
	if h.m.ctx.Err() != nil {
		return false
	}
	if task.resultCh == nil {
		done := make(chan struct{})
		results := make(chan testOutcome, 1)
		task.resultCh = results
		h.pending.Store(task.outboundTag, done)
		h.workers.Add(1)
		go func() {
			defer h.workers.Done()
			defer close(done)
			defer h.pending.Delete(task.outboundTag)
			select {
			case <-h.m.ctx.Done():
			case outcome := <-results:
				// dropCheck means no comparison path answered. Keep the old
				// selection and latency; a global outage proves nothing.
				if errors.Is(outcome.err, errNothingProved) || h.m.ctx.Err() != nil {
					return
				}
				delay := max(1, int(outcome.history.Delay))
				if outcome.err != nil || outcome.history.Delay == TimeoutDelay {
					delay = -1
				}
				h.result(task.outboundTag, delay)
			}
		}()
	}
	h.workers.Add(1)
	go func() {
		defer h.workers.Done()
		h.m.executeTask(task)
	}()
	return true
}

// Probe supplies the host's ordinary latency measurement to the same state
// that counts business failures. Joining a priority check avoids a second
// probe racing it and erasing proof that a ping-only server is unusable.
func (h *HarmonyHealth) Probe(ctx context.Context, tag string, regular, confirm bool, ping func() int) int {
	m := h.m
	s := m.getState(tag)
	s.mu.Lock()
	for {
		wait, priority := h.pending.Load(tag)
		if !priority && !s.testing {
			break
		}
		done := s.testDone
		if priority {
			done = wait.(chan struct{})
		}
		s.mu.Unlock()
		select {
		case <-ctx.Done():
			return -1
		case <-m.ctx.Done():
			return -1
		case <-done:
		}
		s.mu.Lock()
		if priority && !s.testing {
			delay := s.history.Delay
			s.mu.Unlock()
			if delay == TimeoutDelay || delay == 0 {
				return -1
			}
			return int(delay)
		}
	}
	s.testing = true
	s.testDone = make(chan struct{})
	worked := s.workedLocked()
	s.mu.Unlock()
	defer func() {
		s.mu.Lock()
		s.testing = false
		close(s.testDone)
		s.mu.Unlock()
	}()
	delay := ping()
	if delay <= 0 && (confirm || regular && m.asksAgain(&testTask{outboundTag: tag}, s, worked)) {
		select {
		case <-ctx.Done():
			return -1
		case <-m.ctx.Done():
			return -1
		case <-time.After(testAgainWait):
			delay = ping()
		}
	}
	if delay > 0 && ctx.Err() == nil {
		// A node that answered the URL test but failed the sites must
		// demonstrate that the sites work again before rejoining.
		if sites := s.failedSites.Load(); sites != nil && !h.recheck(ctx, s, sites) {
			delay = -1
		}
	}
	if ctx.Err() == nil && m.ctx.Err() == nil {
		s.mu.Lock()
		s.history = adapter.URLTestHistory{Time: time.Now(), Delay: TimeoutDelay}
		s.tentative = false
		if delay > 0 {
			s.history.Delay = uint16(delay)
		} else {
			s.answeredConn.Store(false)
		}
		s.mu.Unlock()
	}
	return delay
}

// carriesSites uses the service's lifetime. A user-cancellable batch has
// a shorter one. Give both phases of the upstream TLS proof that lifetime
// and never forget the failed sites merely because the batch was cancelled.
func (h *HarmonyHealth) recheck(parent context.Context, s *outboundState, known *[]string) bool {
	h.gate.Lock()
	if h.m.ctx.Err() != nil || parent.Err() != nil {
		h.gate.Unlock()
		return false
	}
	h.workers.Add(1)
	h.gate.Unlock()
	defer h.workers.Done()
	ctx, cancel := context.WithCancel(parent)
	stop := context.AfterFunc(h.m.ctx, cancel)
	defer stop()
	defer cancel()
	check := &OutboundMonitoring{ctx: ctx, logger: h.m.logger, harmony: h, urlTestTimeout: h.m.urlTestTimeout}
	check.registry.Store(h.m.reg())
	sites := *known
	_, err := check.checkSites(s.outbound, adapter.URLTestHistory{}, sites)
	if err != nil && ctx.Err() == nil {
		check.parkLazy.Store(h.m.parkLazy.Load())
		check.active.Store(h.m.active.Load())
		if site, _ := check.siteThatAnswers(s, sites); site != "" {
			h.m.answered.add(site)
			return false
		}
	}
	if ctx.Err() != nil {
		return false
	}
	s.failedSites.CompareAndSwap(known, nil)
	return true
}

// Cancel may be called under the controller mutex. Wait must not be.
func (h *HarmonyHealth) Cancel() {
	h.gate.Lock()
	h.m.cancel()
	h.gate.Unlock()
}

func (h *HarmonyHealth) Wait() { h.workers.Wait() }
