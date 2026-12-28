package main

import (
	"time"

	"github.com/hiddify/hiddify-core/v2/config"
)

const (
	pathStall    = 5 // local evidence, not a reported change of default network
	pathBusiness = 6 // internal only: confirmed by the upstream site comparison
)

type pathCheck struct {
	start  time.Time
	reason int
	single bool
	local  *regionChoice
}

func (c *controller) startPathLocked(reason int) *pathCheck {
	c.logPathLocked(reason, "start", 0)
	return &pathCheck{reason: reason, start: time.Now()}
}

// For this recovery only, rank local alternatives before leaving a
// country. The user's explicit rules and the independent rule pools
// retain their own membership and ordering.
func (c *controller) recoveryRegionLocked() *regionChoice {
	if c.engine.secondary || c.settings.preferFirst() || c.state.Selected >= 0 {
		return nil
	}
	codes := make([]string, len(c.engine.out))
	c.keepCountriesLocked(codes)
	if codes[c.state.Active] == "" {
		return nil
	}
	return &regionChoice{codes: codes, same: true}
}

func (c *controller) rankingRegionLocked() *regionChoice {
	if c.job != nil && c.job.path != nil && c.job.path.local != nil {
		r := *c.job.path.local
		if c.regions != nil {
			r.allowed = c.regions.allowed
			r.codes = c.regions.codes
		}
		return &r
	}
	return c.regions
}

// A network event is a liveness check, not a request to optimize latency.
// Periodic plain-latency scans keep refreshing the standby measurements
// without evicting a working exit. Explicit tests and scored modes retain
// their own ranking semantics.
func (c *controller) holdMemberLocked(b *batch) bool {
	i := b.previous.Active
	if c.regionBlocked || b.previous.Distributed || i < 0 || c.state.Active != i ||
		c.state.Delays[i] <= 0 || !c.regions.admits(i) {
		return false
	}
	return b.path != nil || b.trigger == triggerSchedule && c.settings.AutoMode == config.DefaultProxyLowest &&
		c.settings.transferPlan().candidates == 0
}

// Only use country hints as a tie-breaker on failure. They never expand
// an allowlist, and an unknown country never counts as a local match.
func (c *controller) recoveryCandidatesLocked(active int) (near, other []int) {
	r := c.rankingRegionLocked()
	want := r.preferred(active)
	for i, out := range c.engine.out {
		if i == active || out == nil || !c.regions.admits(i) || c.engine.keep != nil && c.engine.keep.excluded[i] {
			continue
		}
		if want != "" && r.codes[i] == want {
			near = append(near, i)
		} else {
			other = append(other, i)
		}
	}
	return
}

// Prove the existing route first, including the stale-transport retry in
// checkOutbound and a delayed confirmation. Never switch based on a cached
// delay from a different network. Manual and fixed selections stop here.
func (c *controller) recoverMember(b *batch, jitter bool) {
	i := b.previous.Active
	if b.path.reason != pathBusiness {
		c.probeList(b, []int{i}, false)
	}
	c.mu.Lock()
	if c.job != b || c.closed || c.state.Delays[i] > 0 || b.index >= 0 || c.regionBlocked ||
		c.state.Selected >= 0 || c.settings.AutoMode == config.DefaultProxyFirst {
		c.mu.Unlock()
		return
	}
	if c.keep != nil {
		// A new local pick may wake sleepers. Do not change the shortlist
		// on every handoff when the previous winner still works.
		c.keep.settled = false
		c.keep.next = time.Time{}
		c.keep.misses, c.keep.round = 0, 0
		b.confirmActive = false
		c.mu.Unlock()
		c.runKeep(b, -1, "auto", jitter)
		return
	}
	near, other := c.recoveryCandidatesLocked(i)
	round := c.recoveryRound
	for j := range c.state.Delays {
		if j != i {
			c.state.Delays[j] = -2
		}
	}
	c.mu.Unlock()

	// Preserve the balancer's ordering, including first-alive. Bound plain
	// selection to one window per region tier. If neither works, the next
	// cycle tries the original member first and rotates the standby windows.
	if c.engine.balance != nil {
		c.probeList(b, append(near, other...), jitter)
	} else {
		for tier, group := range [][]int{near, other} {
			if len(group) == 0 || b.ctx.Err() != nil {
				continue
			}
			width := max(1, c.settings.Concurrency)
			start := (round % (1 + (len(group)-1)/width)) * width
			window := group[start:min(len(group), start+width)]
			// With an explicit same-country preference, do not conclude
			// that the region is exhausted from the first few failures.
			if tier == 0 && c.settings.PreferSameRegion {
				window = group
			}
			c.probeList(b, window, false)
			c.mu.Lock()
			found := c.job != b || c.closed
			for _, candidate := range window {
				found = found || c.state.Delays[candidate] > 0
			}
			c.mu.Unlock()
			if found {
				break
			}
		}
	}
	// Wi-Fi may have recovered while the standbys were being measured.
	// Give the former route one last chance before changing the exit. A
	// plain ping cannot overturn a confirmed multi-site failure.
	if b.path.reason != pathBusiness && b.ctx.Err() == nil && len(near)+len(other) > 0 {
		b.confirmActive = false
		b.regular = false
		if i < len(b.refresh) {
			b.refresh[i] = false
		}
		c.probeList(b, []int{i}, false)
	}
}

func (c *controller) finishPathLocked(b *batch) {
	for i, d := range c.state.Delays {
		if d == -2 {
			c.state.Delays[i] = b.previous.Delays[i]
		}
	}
	i := c.state.Active
	result := "retained"
	if i >= 0 && c.state.Delays[i] > 0 {
		c.recoveryRound = 0
	} else if b.path.single {
		c.recoveryRound++
	}
	switch {
	case i < 0 || c.regionBlocked || c.state.Delays[i] <= 0:
		result = "unavailable"
	case c.state.Distributed:
		result = "balanced"
	case i != b.previous.Active:
		result = "switched"
	case c.state.Selected >= 0:
		result = "pinned"
	}
	c.logPathLocked(b.path.reason, result, time.Since(b.path.start))
}
