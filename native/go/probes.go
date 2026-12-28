package main

import (
	"context"
	"errors"
	"net/http/httptrace"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/urltest"
)

const speedEndpoint = config.DefaultTransferCheckEndpoint

// Manual speed tests have their own consent, queue and limits. The automatic
// transfer check must never inherit the much larger amount selected here.
type speedPlan struct {
	Size      int
	Direction string
	Mask      string
	Fastest   []int
}

func (p *speedPlan) valid(index, count int) bool {
	if p == nil || !slices.Contains([]int{1, 5, 10, 50}, p.Size) ||
		(p.Direction != "download" && p.Direction != "upload" && p.Direction != "both") {
		return false
	}
	if index >= 0 {
		return index < count && p.Mask == "" && len(p.Fastest) == 0
	}
	if len(p.Fastest) == 0 {
		return len(p.Mask) == count && strings.Contains(p.Mask, "1") && strings.Trim(p.Mask, "01") == ""
	}
	if p.Mask != "" || len(p.Fastest) > 50 {
		return false
	}
	for k, i := range p.Fastest {
		if i < 0 || i >= count || slices.Contains(p.Fastest[:k], i) {
			return false
		}
	}
	return true
}

// Compatibility flags appear only after a handshake used a legacy path.
// Do not wake dormant nodes or expose server names to the UI.
func (c *controller) upgrades() []int {
	p := c.engine
	if p.manager == nil {
		return nil
	}
	now := time.Now()
	var indices []int
	for i, out := range p.out {
		if out == nil {
			continue
		}
		tag := nodeTag(i)
		if p.secondary {
			tag = chainMemberTag(i)
		} else if c.settings.ChainStatus == config.ChainStatusExtraSecurity && !c.settings.usesProvider() && p.chain == nil {
			tag = "hdy-entry-" + strconv.Itoa(i)
		}
		if len(adapter.SunsetWarnings(p.manager, tag, now)) > 0 {
			indices = append(indices, i)
		}
	}
	return indices
}

func invalidNodes(p *proxySet) []int {
	var invalid []int
	for i, out := range p.out {
		if out == nil {
			continue
		}
		// A timed-out server is still a readable configuration. A lazy
		// constructor failing before an outbound exists is a separate error.
		lazy, ok := out.(adapter.LazyOutbound)
		if out.Status() == adapter.StatusFailed && (ok && !lazy.Loaded() || strings.HasPrefix(adapter.DisplayType(out), "Invalid:")) {
			invalid = append(invalid, i)
		}
	}
	return invalid
}

// Bound overlapping cancelled work as well as a single scan. Manual changes
// preempt a scan and never wait for all of its remaining members.
var probeSlots = make(chan struct{}, 16)
var transferSlots = make(chan struct{}, 3)

type result struct {
	delay, down, up, jitter int
	failure                 string
}

func probe(ctx context.Context, out adapter.Outbound, s settings, refresh, measureJitter bool) (r result) {
	r = result{-1, -1, -1, -1, ""}
	if out == nil { // the same member cannot also be its own detour
		return
	}
	// Malformed protocol options are private to this lazy member.
	defer func() {
		if recover() != nil {
			r = result{-1, -1, -1, -1, "network"}
		}
	}()
	select {
	case probeSlots <- struct{}{}:
		defer func() { <-probeSlots }()
	case <-ctx.Done():
		return
	}
	if ctx.Err() != nil {
		return
	}
	release := adapter.AcquireOutbound(out)
	defer release()
	timeout := time.Duration(s.TimeoutMs) * time.Millisecond
	{
		test, cancel := context.WithTimeout(ctx, timeout)
		defer cancel()
		ms, err := checkOutbound(test, out, s.TestURL, timeout, refresh)
		if err != nil {
			r.failure = metadataFailure(err)
		}
		if err == nil && test.Err() == nil {
			r.delay = max(int(ms), 1)
			if measureJitter {
				// Like v6.2.1, a fresh connection and five timed HEADs.
				// A server closing keep-alive does not invalidate the ping.
				jctx, stop := context.WithTimeout(ctx, timeout)
				defer stop()
				if jitter, err := urltest.URLTestJitter(jctx, s.TestURL, out); err == nil {
					r.jitter = int(jitter)
				}
			}
		}
		return
	}
}

// On a network handoff an existing multiplexed connection may still be
// usable. Let it prove that first. Reserve part of the same timeout budget
// for one fresh handshake. An HTTP error or a failed certificate validation
// is already a reply, not evidence that the underlying connection is stale.
func checkOutbound(ctx context.Context, out adapter.Outbound, target string, timeout time.Duration, refresh bool) (uint16, error) {
	listener, canReset := out.(adapter.InterfaceUpdateListener)
	if !refresh || !canReset {
		return urltest.URLTest(ctx, target, out)
	}
	first, cancel := context.WithTimeout(ctx, timeout*2/3)
	ms, err := urltest.URLTest(first, target, out)
	cancel()
	if err == nil || ctx.Err() != nil || strings.HasPrefix(err.Error(), "urltest: unexpected HTTP status") || errorCode(err, false) == 3 {
		return ms, err
	}
	listener.InterfaceUpdated(ctx)
	return urltest.URLTest(ctx, target, out)
}

func measure(ctx context.Context, out adapter.Outbound, endpoint string, timeout time.Duration, up, down int) int {
	test, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	start := time.Now()
	if err := urltest.URLTestTransfer(test, endpoint, out, up, down); err != nil || test.Err() != nil {
		return -1
	}
	return max(1, int(float64(up+down)/max(time.Microsecond, time.Since(start)).Seconds()))
}

func (c *controller) manualTransfer(b *batch, i int, download bool) {
	select {
	case transferSlots <- struct{}{}:
		defer func() { <-transferSlots }()
	case <-b.ctx.Done():
		return
	}
	c.mu.Lock()
	if b != c.job || b.ctx.Err() != nil {
		c.mu.Unlock()
		return
	}
	values := c.state.Uploads
	if download {
		values = c.state.Downloads
	}
	values[i] = -2
	c.mu.Unlock()
	rate := -1
	func() {
		defer func() { _ = recover() }()
		out := c.engine.out[i]
		if out == nil {
			return
		}
		release := adapter.AcquireOutbound(out)
		defer release()
		up, down := b.plan.Size<<20, 0
		if download {
			up, down = 0, up
		}
		rate = measure(b.ctx, out, c.transferURL, 2*time.Minute, up, down)
	}()
	c.mu.Lock()
	if b == c.job && b.ctx.Err() == nil {
		values[i] = rate
	}
	c.mu.Unlock()
}

type batch struct {
	path                   *pathCheck
	health                 *nodeHealth
	regular                bool
	trigger                switchTrigger
	pick, activeFailure    switchReason
	plan                   *speedPlan
	wake                   bool
	confirmActive          bool
	deferredMember         int // one-based fallback while testing the previous region
	ctx                    context.Context
	cancel                 context.CancelFunc
	previous               status
	index                  int
	speed, manual, applied bool
	done                   chan int
	refresh                []bool
	revision               uint64
}

type selection struct {
	selected, active int
	balanced         bool
	expires          time.Time
}

type controller struct {
	regionBlocked  bool
	regions        *regionChoice
	rankScratch    []int
	health         *nodeHealth
	healthTarget   *atomic.Pointer[nodeHealth]
	healthDecision bool
	keep           *keepState
	inspection     *inspectionState
	mu             sync.Mutex
	wg             sync.WaitGroup
	state          status
	settings       settings
	engine         *proxySet
	job            *batch
	timer          *time.Timer
	back           selection
	autoSwitchedAt time.Time
	closed         bool
	refresh        []bool
	revision       uint64
	pendingPath    *pathCheck
	recoveryRound  int
	awaitProvider  bool
	nextTransfer   time.Time
	transferURL    string
	jitters        []int
	failures       []string
}

func newController(s settings, n int) *controller {
	return &controller{settings: s, state: emptyStatus(n), transferURL: speedEndpoint}
}

func (c *controller) run() {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.setupKeepTopLocked()
	c.refreshRegionsLocked()
	c.resetHealthLocked()
	c.recordInitialLocked()
	if c.state.Selected < 0 || c.keep != nil || len(c.engine.rulePools) > 0 {
		c.probeReadyLocked(triggerStart)
	}
}

// Provider initialization runs in the upstream service. The UI polls status
// while it is pending and can always stop without waiting for a test cycle.
func (c *controller) probeReadyLocked(trigger switchTrigger) {
	if c.pendingPath == nil && c.keep == nil && len(c.engine.rulePools) == 0 && c.state.Selected < 0 && c.settings.AutoMode == config.DefaultProxyFirst && !c.regionBlocked {
		return
	}
	// The shared exit can be waiting on an unreachable primary. Test only
	// the entry candidates so we can recover without bypassing the exit.
	c.awaitProvider = c.settings.usesProvider() && !c.settings.fixedProvider() && c.engine.providerStatus() != "ready"
	if !c.awaitProvider {
		index := c.state.Selected
		if c.keep != nil || len(c.engine.rulePools) > 0 {
			index = -1
		}
		path := c.pendingPath
		c.pendingPath = nil
		if path != nil {
			trigger = triggerNetwork
			if c.settings.AutoMode == config.DefaultProxyFirst && !c.regionBlocked && c.keep == nil && len(c.engine.rulePools) == 0 {
				index = c.state.Active
			}
		} else if trigger == triggerSchedule && c.state.Active >= 0 && c.state.Delays[c.state.Active] < 0 &&
			!c.state.Distributed && !c.regionBlocked && c.state.Selected < 0 {
			// All routes failed and Wi-Fi returned without a second callback.
			// A quick answer elsewhere is not proof against the old member.
			path = c.startPathLocked(pathStall)
		}
		c.beginProbeLocked("auto", index, nil, trigger, path)
	}
}

func (c *controller) shutdown() {
	c.mu.Lock()
	c.closed = true
	c.resetHealthLocked()
	c.cancelLocked()
	c.mu.Unlock()
	c.wg.Wait()
}

func (c *controller) networkLocked(reason int) {
	if reason == pathStall && c.job != nil && (c.job.path != nil || c.job.manual || c.job.speed) {
		return
	}
	if reason != pathStall && c.inspection != nil {
		// A roaming provider may change egress even with the same proxy tag.
		c.inspection.close()
	}
	if group := c.engine.balance; group != nil {
		group.forgetRecent(-1)
	}
	// Router.ResetNetwork closes the DNS transports, not the cached answers.
	// Calling NetworkManager.ResetNetwork here would also tear down all flows.
	if !c.engine.secondary {
		c.engine.router.ResetNetwork()
		c.engine.dns.ClearCache()
	}
	if child := c.engine.chain; child != nil {
		child.mu.Lock()
		if !child.closed {
			child.networkLocked(reason)
		}
		child.mu.Unlock()
	}
	if service, ok := c.engine.provider.(adapter.InterfaceUpdateListener); ok && reason != pathStall {
		service.InterfaceUpdated(context.Background())
	}
	if reason != pathStall {
		c.revision++
	}
	c.refreshRegionsLocked()
	if reason != pathStall {
		c.resetHealthLocked()
	}
	c.refresh = make([]bool, len(c.engine.out))
	for i, out := range c.engine.out {
		lazy, ok := out.(adapter.LazyOutbound)
		c.refresh[i] = !ok || lazy.Loaded()
	}
	// A user selection in progress owns its result. Follow it with a fresh
	// test on the new network, without changing manual mode or closing TUN.
	c.pendingPath = c.startPathLocked(reason)
	if c.job != nil && c.job.manual && !c.job.applied {
		return
	}
	c.cancelLocked()
	c.probeReadyLocked(triggerNetwork)
}

func (c *controller) scheduleLocked() {
	if c.closed || c.state.Active < 0 || c.job != nil {
		return
	}
	if c.pendingPath != nil {
		c.probeReadyLocked(triggerNetwork)
		return
	}
	if c.keep == nil && len(c.engine.rulePools) == 0 && (c.state.Selected >= 0 || c.settings.AutoMode == config.DefaultProxyFirst) {
		return
	}
	wait := time.Duration(c.settings.IntervalSec) * time.Second
	if c.state.Delays[c.state.Active] < 0 {
		wait = min(wait, 10*time.Second)
	}
	c.timer = time.AfterFunc(c.keepWaitLocked(wait), func() {
		c.mu.Lock()
		defer c.mu.Unlock()
		if !c.closed && c.job == nil && (c.state.Selected < 0 || c.keep != nil || len(c.engine.rulePools) > 0) {
			c.probeReadyLocked(triggerSchedule)
		}
	})
}

func (c *controller) cancelLocked() {
	c.awaitProvider = false
	if c.timer != nil {
		c.timer.Stop()
		c.timer = nil
	}
	b := c.job
	if b == nil {
		return
	}
	b.cancel()
	for i, delay := range c.state.Delays {
		if delay == -2 {
			c.state.Delays[i] = b.previous.Delays[i]
		}
		if c.state.Downloads[i] <= -2 {
			c.state.Downloads[i] = b.previous.Downloads[i]
		}
		if c.state.Uploads[i] <= -2 {
			c.state.Uploads[i] = b.previous.Uploads[i]
		}
	}
	if b.manual && !b.applied {
		b.done <- cancelled
	}
	c.job = nil
	c.state.Testing = false
}

// Start an asynchronous batch. The active member is measured first, followed
// by the other members in profile order. Only manual selection waits on done.
func (c *controller) beginLocked(op string, index int) *batch {
	return c.beginCommandLocked(op, index, nil)
}

func (c *controller) beginCommandLocked(op string, index int, plan *speedPlan) *batch {
	return c.beginProbeLocked(op, index, plan, commandTrigger(op, index), nil)
}

func (c *controller) beginProbeLocked(op string, index int, plan *speedPlan, trigger switchTrigger, path *pathCheck) *batch {
	c.cancelLocked()
	c.refreshRegionsLocked()
	ctx, cancel := context.WithCancel(context.Background())
	b := &batch{ctx: ctx, cancel: cancel, index: index, manual: op == "select", speed: op == "speed", previous: c.state.clone(), done: make(chan int, 1)}
	b.refresh = slices.Clone(c.refresh)
	b.plan = plan
	b.revision = c.revision
	b.wake = op == "wake"
	b.health = c.health
	if b.manual && index >= 0 {
		// A manual choice checks only that candidate, never other exits.
		b.health = nil
	}
	b.regular = op == "auto" && (c.keep == nil || !c.keep.settled)
	b.trigger = trigger
	b.path = path
	// In addition to the fork's live carriers, keep the old guarantee for
	// a working but idle selection. A settled Keep Top pick retries failed
	// members before committing the pick.
	b.confirmActive = op == "auto" && index < 0 && b.previous.Active >= 0 &&
		b.previous.Selected < 0 && !b.previous.Distributed && b.previous.Delays[b.previous.Active] > 0 &&
		c.settings.AutoMode != config.DefaultProxyFirst && (c.keep == nil || !c.keep.settled)
	if path != nil && c.state.Active >= 0 && !c.state.Distributed && !c.regionBlocked {
		b.confirmActive = true
		path.local = c.recoveryRegionLocked()
		path.single = (c.keep == nil || c.keep.settled) && len(c.engine.rulePools) == 0
		if path.single && path.reason < pathStall {
			// The monitoring fork needs comparison candidates to confirm
			// business failures, even after a healthy single-member check.
			// Selection still requires fresh measurements in recoverMember.
			c.seedHealthLocked()
		}
	}
	if op == "select" && index < 0 && c.settings.AutoMode == config.DefaultProxyFirst {
		// Switching back to the fixed profile default tests just that path.
		index = c.engine.preferred
	}
	// A manual pin needs just one ping. Its selection deadline must not
	// include a second connection for jitter, which only affects ranking.
	measureJitter := index < 0 && c.state.Active >= 0 && c.engine.balance != nil && (op == "select" || c.state.Selected < 0) &&
		c.settings.jitterWeight() != 0
	if measureJitter && len(c.jitters) != len(c.state.Delays) {
		c.jitters = make([]int, len(c.state.Delays))
	}
	c.job = b
	c.state.Testing = true
	c.state.Code = ok
	var jobs []int
	if b.speed {
		if index >= 0 {
			jobs = []int{index}
		} else {
			jobs = slices.Clone(plan.Fastest)
			for i, bit := range plan.Mask {
				if bit == '1' {
					jobs = append(jobs, i)
				}
			}
			// Recheck against this session: Keep Top may have changed while
			// the user was deciding. Never substitute an unapproved member.
			blocked := make([]bool, len(c.state.Delays))
			for _, group := range [][]int{c.state.Excluded, c.state.Sleeping, invalidNodes(c.engine)} {
				for _, i := range group {
					blocked[i] = true
				}
			}
			jobs = slices.DeleteFunc(jobs, func(i int) bool { return blocked[i] || c.engine.out[i] == nil })
		}
		for _, i := range jobs {
			if plan.Direction != "upload" {
				c.state.Downloads[i] = -3
			}
			if plan.Direction != "download" {
				c.state.Uploads[i] = -3
			}
		}
	} else if path != nil && path.single {
		if path.reason != pathBusiness {
			c.state.Delays[c.state.Active] = -2
		}
	} else if c.keep == nil {
		if index < 0 && c.state.Active >= 0 {
			jobs = append(jobs, c.state.Active)
		}
		for i := range c.state.Delays {
			if (index >= 0 && index != i) || (c.engine.keep != nil && c.engine.keep.excluded[i]) {
				continue
			}
			c.state.Delays[i] = -2
			if index >= 0 || i != c.state.Active {
				jobs = append(jobs, i)
			}
		}
	}
	c.wg.Add(1)
	go func() {
		defer c.wg.Done()
		if path != nil && path.single {
			c.recoverMember(b, measureJitter)
		} else if c.keep != nil && !b.speed {
			c.runKeep(b, index, op, measureJitter)
		} else {
			c.probeList(b, jobs, measureJitter)
		}
		if b.manual && b.index < 0 {
			c.mu.Lock()
			if c.job == b && !b.applied && b.deferredMember != 0 && !c.closed {
				c.commitSelectionLocked(b, b.deferredMember-1)
			}
			c.mu.Unlock()
		}
		var samples map[int]transferSample
		if path == nil && index < 0 && (op == "auto" || op == "select") {
			samples = c.checkTransfers(b)
		}
		c.mu.Lock()
		defer c.mu.Unlock()
		if c.job != b {
			return
		}
		if !b.speed && b.revision == c.revision && c.state.Active >= 0 {
			if b.manual && b.applied && b.health != c.health {
				c.seedHealthLocked()
			}
			if (b.trigger == triggerHealth || c.regions != nil || path != nil) && c.state.Delays[c.state.Active] < 0 && c.engine.balance == nil {
				c.chooseHealthyLocked()
			}
			c.updateRuleGroupsLocked()
			if c.regionBlocked && c.state.Selected < 0 && c.engine.balance == nil {
				if c.settings.AutoMode == config.DefaultProxyFirst {
					for j, d := range c.rankedDelaysLocked() {
						if d > 0 {
							c.chooseLocked(j)
							break
						}
					}
				} else {
					c.chooseHealthyLocked()
				}
			}
		}
		if !b.speed && b.revision == c.revision && c.state.Active >= 0 && c.state.Selected < 0 &&
			c.engine.balance != nil && (!b.manual || b.applied) && !c.holdMemberLocked(b) {
			c.updateBalanceLocked(samples)
		}
		if path != nil {
			c.finishPathLocked(b)
		}
		if b.manual && !b.applied {
			b.done <- unreachable
		}
		b.cancel()
		c.job = nil
		c.state.Invalid = invalidNodes(c.engine)
		c.state.Testing = false
		c.scheduleLocked()
	}()
	return b
}

func (c *controller) updateBalanceLocked(samples map[int]transferSample) {
	group := c.engine.balance
	delays := c.rankedDelaysLocked()
	history := c.settings.scoreHistory(delays, c.jitters, samples)
	if c.engine.secondary {
		for i, out := range c.engine.out {
			if out != nil {
				history[out.Tag()] = history[nodeTag(i)]
			}
		}
	}
	winner, err := group.updateRegional(c.engine.out, history, c.regions != nil)
	if err != nil || (winner >= 0 && !c.routeLocked(winner, true)) {
		c.state.Code = selectorFailed
	}
}

func (c *controller) probeList(b *batch, indices []int, measureJitter bool) {
	workers := min(c.settings.Concurrency, len(indices))
	if b.speed {
		// Avoid competition for the same radio between large transfers.
		workers = min(workers, 1)
	}
	var group sync.WaitGroup
	var cursor atomic.Int32
	for range workers {
		group.Add(1)
		go func() {
			defer group.Done()
			for b.ctx.Err() == nil {
				n := int(cursor.Add(1)) - 1
				if n >= len(indices) {
					return
				}
				i := indices[n]
				if b.speed {
					if b.plan.Direction != "upload" {
						c.manualTransfer(b, i, true)
					}
					if b.plan.Direction != "download" {
						c.manualTransfer(b, i, false)
					}
					continue
				}
				out := c.engine.out[i]
				refresh := len(b.refresh) > 0 && b.refresh[i]
				r := result{-1, -1, -1, -1, ""}
				attempts := 0
				ping := func() int {
					attempts++
					if attempts == 2 && b.path != nil && i == b.previous.Active {
						c.mu.Lock()
						if c.job == b {
							c.logPathLocked(b.path.reason, "retry", time.Since(b.path.start))
						}
						c.mu.Unlock()
					}
					r = probe(b.ctx, out, c.settings, refresh, measureJitter)
					refresh = false
					return r.delay
				}
				failure := noDetail
				if b.health != nil && out != nil {
					measured := b.health.Probe(b.ctx, out.Tag(), b.regular, b.confirmActive && i == b.previous.Active, ping)
					// A site proof can fail after a successful ping, or take
					// precedence over the pending ordinary scan altogether.
					if measured < 0 && (r.delay > 0 || attempts == 0) {
						failure = reasonHealth
					}
					r.delay = measured
					if r.delay < 0 && r.failure == "" {
						r.failure = "network"
					}
				} else {
					ping()
					if r.delay <= 0 && b.confirmActive && i == b.previous.Active {
						select {
						case <-b.ctx.Done():
							return
						case <-time.After(time.Second):
						}
						ping()
					}
				}
				if r.delay < 0 && attempts > 1 && failure == noDetail {
					failure = reasonRetryFailed
				}
				c.record(b, i, r, failure)
			}
		}()
	}
	group.Wait()
}

func (c *controller) chooseLocked(i int) bool {
	previous := c.state.Active
	if !c.routeLocked(i, false) {
		return false
	}
	if previous != i {
		c.autoSwitchedAt = time.Now()
	}
	return true
}

// Match v6.2.1's lowest-delay tolerance and minStay. A confirmed outage
// overrides both. Cached startup latency only determines the first dial.
func (c *controller) stayingLocked() bool {
	return !c.autoSwitchedAt.IsZero() && time.Since(c.autoSwitchedAt) < 30*time.Second
}

func (c *controller) fasterLocked(current, challenger int) bool {
	return challenger > 0 && (current <= 0 ||
		!c.stayingLocked() && current-challenger > latencyThreshold(current, c.settings.ToleranceMs))
}

func latencyThreshold(current, tolerance int) int {
	return max(tolerance, int(float64(current)*config.BalancerToleranceRatio))
}

func (c *controller) routeLocked(i int, balanced bool) bool {
	target := nodeTag(i)
	distributed := balanced && c.engine.balance.distributed()
	if balanced {
		target = balanceTag
	}
	if c.engine.secondary {
		if balanced {
			target = chainBalanceTag
		} else {
			target = chainMemberTag(i)
		}
	}
	if distributed && !c.state.Distributed {
		c.engine.balance.forgetRecent(-1)
	}
	before := c.engine.selector.Selected("tcp")
	if !c.engine.selector.SelectOutbound(target) {
		return false
	}
	if c.settings.fixedProvider() && (before == nil || before.Tag() != target) {
		if service, ok := c.engine.provider.(adapter.InterfaceUpdateListener); ok {
			service.InterfaceUpdated(context.Background())
		}
	}
	if !distributed && c.state.Distributed {
		c.engine.balance.forgetRecent(-1)
	}
	c.recordSwitchLocked(i, distributed)
	c.regionBlocked = false
	c.state.Active = i
	c.state.Distributed = distributed
	return true
}

func (c *controller) commitSelectionLocked(b *batch, i int) bool {
	before := c.engine.selector.Selected("tcp").Tag()
	old := selection{c.state.Selected, c.state.Active, before == balanceTag || before == chainBalanceTag, time.Now().Add(30 * time.Second)}
	if !c.routeLocked(i, false) {
		return false
	}
	c.autoSwitchedAt = time.Time{}
	c.back = old
	c.state.Selected = b.index
	if c.state.Selected >= 0 || old.selected >= 0 || c.health == nil {
		c.resetHealthLocked()
	}
	b.applied = true
	b.done <- ok
	return true
}

func (c *controller) record(b *batch, i int, r result, failure switchReason) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if b != c.job || c.closed {
		return
	}
	state := &c.state
	if i == state.Active && (r.delay > 0 || failure != noDetail) {
		b.activeFailure = failure
	}
	state.Delays[i] = r.delay
	if c.keep != nil {
		c.keep.note(i, r.delay)
	}
	if len(c.failures) != len(state.Delays) {
		c.failures = make([]string, len(state.Delays))
	}
	c.failures[i] = r.failure
	if r.delay < 0 && state.Distributed {
		c.engine.balance.forgetRecent(i)
	}
	if r.jitter >= 0 && i < len(c.jitters) {
		c.jitters[i] = r.jitter
	}
	if b.revision == c.revision && len(c.refresh) > 0 {
		c.refresh[i] = false
	}
	if state.Active < 0 {
		return
	} // offline
	if c.keep != nil && b.index < 0 && c.settings.AutoMode != config.DefaultProxyFirst &&
		!c.keep.valid(i, r.delay) && !c.keep.plan.pinned[i] {
		return
	}
	if b.manual && !b.applied {
		if r.delay <= 0 || b.index < 0 && !c.regions.admits(i) {
			return
		}
		if want := c.regions.preferred(state.Active); b.index < 0 && want != "" && c.regions.codes[i] != want &&
			c.settings.AutoMode != config.DefaultProxyFirst {
			if b.deferredMember == 0 || r.delay < state.Delays[b.deferredMember-1] {
				b.deferredMember = i + 1
			}
			return
		}
		if !c.commitSelectionLocked(b, i) {
			return
		}
	}
	if state.Selected >= 0 || b.index >= 0 || c.settings.AutoMode == config.DefaultProxyFirst {
		return
	}
	if b.path != nil || c.holdMemberLocked(b) {
		return
	}
	if c.regions != nil && (c.keep != nil || c.engine.balance != nil) {
		// The final planner uses a region-filtered view. An early result
		// must not briefly select an ineligible node before it runs.
		return
	}
	if c.keep != nil {
		// A scan may visit only a fraction of the profile. Do not rank
		// stale samples from prior picks alongside this stage's replies.
		if b.previous.Active >= 0 && b.previous.Delays[b.previous.Active] > 0 {
			// finishKeep will commit a replacement after any retries.
			return
		}
		if !state.Distributed && !c.settings.preferFirst() && r.delay > 0 && state.Delays[state.Active] <= 0 &&
			(state.Delays[state.Active] != -2 || b.previous.Delays[state.Active] <= 0) {
			c.chooseLocked(i)
		}
		return
	}
	if c.engine.balance != nil {
		// Don't churn a working pool as results trickle in. On a cold start
		// there can be many members behind the first usable reply.
		if !state.Distributed && !c.settings.preferFirst() && r.delay > 0 && state.Delays[state.Active] <= 0 &&
			(state.Delays[state.Active] != -2 || b.previous.Delays[state.Active] <= 0) {
			c.chooseLocked(i)
		}
		return
	}
	best := state.Active
	delays := c.regionDelaysLocked(state.Delays, true)
	for candidate, ms := range delays {
		if ms > 0 && (delays[best] <= 0 || ms < delays[best]) {
			best = candidate
		}
	}
	old := delays[state.Active]
	// On later scans, wait for the working member's result before
	// replacing it. On a cold start, use the first confirmed reply.
	if old == -2 && b.previous.Delays[state.Active] > 0 {
		return
	}
	// In transfer modes keep a working selection until the whole batch
	// has a score. A failed member still yields to the first live one.
	if old > 0 && c.settings.transferPlan().candidates > 0 {
		return
	}
	if c.fasterLocked(old, delays[best]) {
		c.chooseLocked(best)
	}
}

// Hiddify v6.2.1 v2/config/auto_mode.go. A plain latency check transfers
// nothing. Speed mode always needs a meaningful download, even with no
// optional transfer sizes selected.
type transferPlan struct {
	candidates, up, down int
	speed                bool
}

func (s settings) transferPlan() transferPlan {
	var p transferPlan
	if s.TransferCheck && (s.UploadBytes > 0 || s.DownloadBytes > 0) {
		p.candidates, p.up, p.down = 4, s.UploadBytes, s.DownloadBytes
	}
	if s.AutoMode == config.DefaultProxySpeed {
		p.candidates, p.down, p.speed = 6, 512<<10, true
	}
	return p
}

func transferCandidates(delays []int, active, limit int) []int {
	if limit <= 0 || active < 0 {
		return nil
	}
	var indices []int
	for i, ms := range delays {
		if ms > 0 {
			indices = append(indices, i)
		}
	}
	slices.SortStableFunc(indices, func(i, j int) int { return delays[i] - delays[j] })
	indices = indices[:min(limit, len(indices))]
	if delays[active] > 0 && !slices.Contains(indices, active) {
		indices = append(indices, active)
	}
	return indices
}

type transferSample struct {
	ms       int // positive elapsed time, zero for endpoint rejection, -1 for a failed path
	up, down int
}

func transferThrough(ctx context.Context, out adapter.Outbound, endpoint string, p transferPlan) (sample transferSample) {
	sample.ms = -1
	if out == nil || ctx.Err() != nil {
		return
	}
	defer func() {
		if recover() != nil {
			sample = transferSample{ms: -1}
		}
	}()
	select {
	case transferSlots <- struct{}{}:
		defer func() { <-transferSlots }()
	case <-ctx.Done():
		return
	}
	test, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	release := adapter.AcquireOutbound(out)
	defer release()
	start := time.Now()
	// URLTestTransfer sends POST then GET on the same client. Time the
	// boundary without running a second transfer just to report B/s.
	var requests atomic.Int32
	var sent atomic.Int64
	if p.up > 0 && p.down > 0 {
		test = httptrace.WithClientTrace(test, &httptrace.ClientTrace{
			GetConn: func(string) {
				if requests.Add(1) == 2 {
					sent.Store(int64(time.Since(start)))
				}
			},
		})
	}
	err := urltest.URLTestTransfer(test, endpoint, out, p.up, p.down)
	elapsed := time.Since(start)
	if err != nil || test.Err() != nil {
		var rejected *urltest.TransferRejectedError
		if errors.As(err, &rejected) {
			sample.ms = 0 // 429/5xx is not evidence that the route is broken.
		}
		return
	}
	sample.ms = max(1, int(elapsed.Milliseconds()))
	upTime := time.Duration(sent.Load())
	if p.down == 0 {
		upTime = elapsed
	}
	if p.up > 0 && upTime > 0 {
		sample.up = max(1, int(float64(p.up)/upTime.Seconds()))
	}
	if p.down > 0 && elapsed > upTime {
		sample.down = max(1, int(float64(p.down)/(elapsed-upTime).Seconds()))
	}
	return
}

// Match the upstream balancer: a stalled transfer ranks behind every viable
// path only once another has passed. An unmeasured path gets the slowest
// measured time. If the endpoint is down, use delays alone.
func chooseTransfer(delays []int, active int, samples map[int]transferSample, speed, hold bool, tolerance int) int {
	slowest := 0
	for _, sample := range samples {
		slowest = max(slowest, sample.ms)
	}
	score := func(i int) int {
		ms := samples[i].ms
		if delays[i] <= 0 || (slowest > 0 && ms < 0) {
			return 0
		}
		if !speed {
			return delays[i]
		}
		if ms <= 0 {
			ms = slowest
		}
		return delays[i] + ms
	}
	current := score(active)
	best, bestScore := active, current
	for i := range delays {
		if n := score(i); n > 0 && (bestScore == 0 || n < bestScore) {
			best, bestScore = i, n
		}
	}
	if speed {
		tolerance = max(tolerance, current*3/10)
	} else {
		tolerance = latencyThreshold(current, tolerance)
	}
	if current > 0 && (hold || current-bestScore <= tolerance) {
		return active
	}
	return best
}

func (c *controller) checkTransfers(b *batch) (samples map[int]transferSample) {
	p := c.settings.transferPlan()
	if p.candidates == 0 {
		return
	}
	c.mu.Lock()
	if c.closed || c.job != b || b.revision != c.revision || c.state.Selected >= 0 ||
		c.state.Active < 0 || time.Now().Before(c.nextTransfer) {
		c.mu.Unlock()
		return
	}
	indices := transferCandidates(c.rankedDelaysLocked(), c.state.Active, p.candidates)
	if len(indices) == 0 {
		c.mu.Unlock()
		return
	}
	// Charge the cycle up front. Rapid handoffs, cancellation or toggling
	// automatic mode cannot cause repeated transfers inside one interval.
	c.nextTransfer = time.Now().Add(time.Duration(c.settings.IntervalSec) * time.Second)
	for _, i := range indices {
		if p.down > 0 {
			c.state.Downloads[i] = -2
		}
		if p.up > 0 {
			c.state.Uploads[i] = -2
		}
	}
	c.mu.Unlock()

	results := make([]transferSample, len(indices))
	var group sync.WaitGroup
	parallel := min(c.settings.Concurrency, cap(transferSlots))
	if p.speed {
		parallel = 1 // competing streams distort the ranking
	}
	slots := make(chan struct{}, parallel)
	for k, i := range indices {
		slots <- struct{}{}
		group.Add(1)
		go func() {
			defer group.Done()
			defer func() { <-slots }()
			results[k] = transferThrough(b.ctx, c.engine.out[i], c.transferURL, p)
		}()
	}
	group.Wait()
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.job != b || b.revision != c.revision || c.closed {
		return
	}
	samples = make(map[int]transferSample, len(indices))
	for k, i := range indices {
		got := results[k]
		samples[i] = got
		if p.up > 0 {
			c.state.Uploads[i] = transferRate(got.ms, got.up, b.previous.Uploads[i])
		}
		if p.down > 0 {
			c.state.Downloads[i] = transferRate(got.ms, got.down, b.previous.Downloads[i])
		}
	}
	if c.engine.balance == nil {
		current := c.state.Active
		hold := b.previous.Selected < 0 && current == b.previous.Active &&
			b.previous.Delays[current] > 0 && c.stayingLocked()
		best := chooseTransfer(c.rankedDelaysLocked(), current, samples, p.speed, hold, c.settings.ToleranceMs)
		b.pick = reasonTransfer
		c.chooseLocked(best)
	}
	return samples
}

func transferRate(ms, rate, previous int) int {
	if ms < 0 {
		return -1
	}
	if rate > 0 {
		return rate
	}
	return previous
}
