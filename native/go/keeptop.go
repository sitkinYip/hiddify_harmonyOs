package main

import (
	"slices"
	"time"

	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/monitoring"
	"github.com/sagernet/sing-box/option"
)

// A profile's effective override from private storage. Regions and Delays are
// hints for these exact members, not results of this connection's tests.
type keepTopOptions struct {
	Count, MaxPing                                                    int
	Quick, FirstFound                                                 bool
	Tags, Pinned, Countries, Protocols, Transports, Security, Regions []string
	Delays                                                            []int
	Observed                                                          []string
}

func (k *keepTopOptions) valid() bool {
	if k == nil {
		return true
	}
	if k.Count < config.KeepTopAnswering || k.MaxPing < 0 || k.MaxPing > 60000 ||
		len(k.Delays) > maxNodes || len(k.Countries) > 676 || len(k.Regions) > maxNodes || len(k.Observed) > maxNodes {
		return false
	}
	for _, list := range [][]string{k.Tags, k.Pinned, k.Protocols, k.Transports, k.Security} {
		if len(list) > maxNodes {
			return false
		}
		for _, item := range list {
			if item == "" || len(item) > 1024 {
				return false
			}
		}
	}
	for _, cc := range k.Countries {
		if countryField(cc) == "" {
			return false
		}
	}
	for _, cc := range k.Regions {
		if cc != "" && countryField(cc) == "" {
			return false
		}
	}
	for _, cc := range k.Observed {
		if cc != "" && countryField(cc) != cc {
			return false
		}
	}
	return true
}

// A keepPlan belongs to the immutable outbound set, in the same index space
// as the UI. Only static exclusions affect construction. Sleeping is dynamic
// and never removes a proxy a manual selector can still wake up.
type keepPlan struct {
	excluded, pinned []bool
	tags             []string
	indices          map[string]int
	opts             option.KeepTopOptions
	regions          []string
	active           bool
}

func (k *keepTopOptions) plan(nodes []option.Outbound, blocked []bool) *keepPlan {
	n := len(nodes)
	p := &keepPlan{excluded: make([]bool, n), pinned: make([]bool, n), regions: make([]string, n), indices: make(map[string]int, n)}
	input := &option.Options{}
	for _, n := range nodes {
		addProfileNode(input, plainNode(n))
	}
	retain := config.ChosenProxies(input, k.Tags)
	chosen := len(retain) > 0
	if !chosen {
		retain = config.KindProxies(input, &config.HiddifyOptions{
			KeepTopProtocols: k.Protocols, KeepTopTransports: k.Transports, KeepTopSecurity: k.Security,
		})
	}
	pinned := make(map[string]bool, len(k.Pinned))
	for _, name := range k.Pinned {
		pinned[name] = true
	}
	for i, node := range nodes {
		if len(retain) > 0 && !retain[node.Tag] {
			p.excluded[i] = true
			blocked[i] = true
		}
		if blocked[i] {
			continue
		}
		key := nodeTag(i)
		p.indices[key] = i
		p.tags = append(p.tags, key)
		p.pinned[i] = pinned[node.Tag]
		if len(k.Regions) == n {
			p.regions[i] = countryField(k.Regions[i])
		}
		if len(k.Observed) == n && k.Observed[i] != "" {
			p.regions[i] = k.Observed[i]
		}
	}
	if chosen {
		return p
	}
	// Let the pinned core derive the count, first-found target, max RTT,
	// hourly refresh and "no work for small profiles" exactly as on Android.
	// Use disposable options so its Lazy flags never modify the input.
	opts := &option.Options{Experimental: &option.ExperimentalOptions{Monitoring: &option.MonitoringOptions{}}}
	for i, node := range nodes {
		if !blocked[i] {
			opts.Outbounds = append(opts.Outbounds, option.Outbound{Type: node.Type, Tag: nodeTag(i)})
		}
	}
	hopt := &config.HiddifyOptions{
		KeepTop: min(k.Count, maxNodes), KeepTopQuick: k.Quick, KeepTopFirstFound: k.FirstFound,
		KeepTopCountries: k.Countries, KeepTopMaxPing: k.MaxPing,
	}
	if config.ApplyKeepTop(opts, hopt, p.tags) > 0 {
		p.active = true
		p.opts = *opts.Experimental.Monitoring.KeepTop
	}
	return p
}

func (p *keepPlan) eligible(i int) bool {
	return !p.excluded[i] && (len(p.opts.Countries) == 0 || slices.Contains(p.opts.Countries, p.regions[i]))
}

func (p *keepPlan) initial(fallback int) int {
	if fallback < 0 || p.eligible(fallback) {
		return fallback
	}
	for _, tag := range p.tags {
		if i := p.indices[tag]; p.eligible(i) {
			return i
		}
	}
	// An unfamiliar label can still be tested. Never break an explicit
	// selection just because the country could not be determined.
	return fallback
}

type keepHistory struct {
	delay, good int
	when        int64
}

// Mutated only with the controller lock. The planner of a scan is disposable:
// a handover, cancellation or manual switch can't apply a stale winner.
type keepState struct {
	plan          *keepPlan
	history       []keepHistory
	kept          []bool
	next          time.Time
	misses, round int
	settled       bool
}

func (c *controller) setupKeepTopLocked() {
	p := c.engine.keep
	if p == nil {
		return
	}
	c.state.Excluded = nil
	c.state.Sleeping = nil
	for i, excluded := range p.excluded {
		if excluded {
			c.state.Excluded = append(c.state.Excluded, i)
			c.state.Delays[i] = 0
		}
	}
	if !p.active {
		return
	}
	n := len(p.excluded)
	c.keep = &keepState{plan: p, history: make([]keepHistory, n), kept: make([]bool, n)}
	if len(c.settings.KeepTop.Delays) == n {
		for i, d := range c.settings.KeepTop.Delays {
			if d >= -1 && d < 65000 && d != 0 {
				c.keep.note(i, d)
			}
		}
	}
}

func (k *keepState) note(i, d int) {
	h := &k.history[i]
	h.delay, h.when = d, time.Now().Unix()
	if d > 0 {
		h.good = d
	}
}

func (k *keepState) valid(i, d int) bool {
	return k.plan.eligible(i) && d > 0 && (k.plan.opts.MaxDelay <= 0 || d <= int(time.Duration(k.plan.opts.MaxDelay)/time.Millisecond))
}

func (c *controller) wakeLocked(i int) status {
	if i < -1 || i >= len(c.engine.out) || i >= 0 && c.engine.out[i] == nil {
		return c.state.clone().withCode(missingNode)
	}
	if c.job != nil && c.job.manual && !c.job.applied {
		return c.state.clone().withCode(busy)
	}
	c.beginLocked("wake", i)
	if i >= 0 {
		c.state.Delays[i] = -2
	}
	return c.state.clone()
}

// Caller holds the controller mutex. Allow a completed exit lookup to
// supersede the label hint, without sending any new location requests.
func (c *controller) keepCountriesLocked(regions []string) {
	clear(regions)
	if c.settings.KeepTop != nil && len(c.settings.KeepTop.Regions) == len(regions) {
		for i, region := range c.settings.KeepTop.Regions {
			regions[i] = countryField(region)
		}
	}
	c.readExitsLocked(regions)
}

func (k *keepState) newPlan(fill, refresh, explicit bool) *monitoring.HarmonyTop {
	return k.planFor(k.plan.tags, fill, refresh, explicit)
}

func (k *keepState) planFor(tags []string, fill, refresh, explicit bool) *monitoring.HarmonyTop {
	opts := k.plan.opts
	if explicit || refresh {
		opts.FirstFound = false
	}
	if explicit {
		opts.Quick = false
	}
	// Stop exactly when enough answers have been gathered in a small pool.
	// Probe concurrency remains bounded independently of this stage size.
	if opts.FirstFound && opts.FirstFoundCount > 0 {
		opts.Batch = min(10, opts.FirstFoundCount)
	}
	if fill && opts.Count > 0 {
		opts.Batch = min(10, opts.Count)
	}
	h := monitoring.NewHarmonyTop(opts, tags, fill, refresh)
	for _, tag := range tags {
		i := k.plan.indices[tag]
		s := k.history[i]
		h.Seed(tag, k.plan.regions[i], s.delay, s.good, s.when)
	}
	return h
}

// The selector and explicitly pinned guests are extra to the best count.
// A failed guest remains visible but contributes no healthy route.
func (c *controller) keepGuestsLocked(b *batch, i int) bool {
	return c.keep.plan.pinned[i] || c.state.Selected == i ||
		(c.settings.AutoMode == config.DefaultProxyFirst && c.state.Active == i) ||
		(b.wake && (b.index < 0 || b.index == i))
}

func (c *controller) visibleDelaysLocked() []int {
	if c.keep == nil {
		return c.state.Delays
	}
	values := slices.Clone(c.state.Delays)
	for _, i := range c.state.Sleeping {
		values[i] = -1
	}
	for _, i := range c.state.Excluded {
		values[i] = -1
	}
	return values
}

func (c *controller) keepWaitLocked(wait time.Duration) time.Duration {
	k := c.keep
	if k == nil || k.next.IsZero() {
		return wait
	}
	if k.round > 0 {
		return max(time.Second, time.Until(k.next))
	}
	return min(wait, max(time.Second, time.Until(k.next)))
}

func (c *controller) parkLocked(kept []bool) {
	c.activeHealthLocked(kept)
	c.state.Sleeping = nil
	for i, out := range c.engine.out {
		if out != nil && !kept[i] {
			c.state.Sleeping = append(c.state.Sleeping, i)
			if c.engine.balance != nil {
				c.engine.balance.forgetRecent(i)
			}
		}
	}
}

// Do not call Unload while holding the controller lock. A lazy member holds
// open TCP/UDP flows until they end; going to rest never interrupts them.
func (c *controller) releaseSleeping(b *batch) {
	c.mu.Lock()
	if c.job != b || c.closed {
		c.mu.Unlock()
		return
	}
	indices := slices.Clone(c.state.Sleeping)
	out := c.engine.out
	c.mu.Unlock()
	for _, i := range indices {
		if b.ctx.Err() != nil {
			return
		}
		if lazy, ok := out[i].(adapter.LazyOutbound); ok && lazy.Loaded() {
			lazy.Unload()
		}
	}
}

// One pick operates on its own planner and never holds mu during a probe,
// lazy close or retry delay. Cancellation can therefore preempt a large pick.
func (c *controller) runKeep(b *batch, index int, op string, jitter bool) {
	c.mu.Lock()
	if c.job != b || c.closed || c.revision != b.revision {
		c.mu.Unlock()
		return
	}
	k := c.keep
	p := k.plan
	// A same-profile chain can leave a hole in the original index space.
	// Offline requests are made before the node sheet knows the exclusions.
	if index >= 0 && (index >= len(c.engine.out) || c.engine.out[index] == nil) {
		if index < len(c.state.Delays) {
			c.state.Delays[index] = -1
		}
		c.mu.Unlock()
		return
	}
	settled := k.settled
	refresh := settled && !time.Now().Before(k.next)
	full := index < 0 && (!k.settled || refresh || op != "auto")
	explicit := op == "test" || op == "wake"
	if len(p.opts.Countries) > 0 {
		c.keepCountriesLocked(p.regions)
	}
	// A scheduled check normally visits just the winners, then fills any
	// vacancies from the previous order. User-requested tests are exhaustive.
	tags := c.regionTagsLocked(p.tags, false)
	local := c.regionTagsLocked(tags, true)
	planner := k.planFor(local, !full, refresh, explicit)
	var wider *monitoring.HarmonyTop
	if len(local) < len(tags) {
		wider = k.planFor(tags, !full, refresh, explicit)
	}
	var first []int
	if index >= 0 {
		first = append(first, index)
	} else {
		if i := c.state.Active; i >= 0 && (p.eligible(i) || c.keepGuestsLocked(b, i)) {
			first = append(first, i)
		}
		for i, kept := range k.kept {
			if c.engine.out[i] != nil && i != c.state.Active && ((settled && kept) || c.keepGuestsLocked(b, i)) {
				first = append(first, i)
			}
		}
	}
	if index >= 0 {
		for i, kept := range k.kept {
			if kept && i != index {
				planner.Measured(nodeTag(i), k.history[i].delay)
				if wider != nil {
					wider.Measured(nodeTag(i), k.history[i].delay)
				}
			}
		}
	}
	c.mu.Unlock()
	// A dead startup member must not stall the whole first stage. Run the
	// other candidates alongside it, up to the planner's current window.
	if full && !settled {
		batch, _, _ := planner.Next(time.Now())
		for _, tag := range batch {
			if len(first) >= len(batch) {
				break
			}
			if i := p.indices[tag]; !slices.Contains(first, i) {
				first = append(first, i)
			}
		}
	}
	measured := make(map[int]bool)
	measure := func(batch []int) bool {
		if len(batch) == 0 {
			return b.ctx.Err() == nil
		}
		c.mu.Lock()
		if c.job != b || c.closed || c.revision != b.revision {
			c.mu.Unlock()
			return false
		}
		for _, i := range batch {
			c.state.Delays[i] = -2
		}
		c.mu.Unlock()
		c.probeList(b, batch, jitter)
		c.mu.Lock()
		defer c.mu.Unlock()
		if c.job != b || c.closed || c.revision != b.revision {
			return false
		}
		for _, i := range batch {
			measured[i] = true
			planner.Measured(nodeTag(i), c.state.Delays[i])
			if wider != nil {
				wider.Measured(nodeTag(i), c.state.Delays[i])
			}
		}
		return true
	}
	if !measure(first) {
		return
	}
	if op == "auto" && settled {
		c.mu.Lock()
		if c.job != b || c.closed || c.revision != b.revision {
			c.mu.Unlock()
			return
		}
		var retry []int
		for _, i := range first {
			if k.kept[i] && !k.valid(i, k.history[i].delay) && p.eligible(i) {
				retry = append(retry, i)
			}
		}
		c.mu.Unlock()
		if len(retry) > 0 {
			select {
			case <-b.ctx.Done():
				return
			case <-time.After(monitoring.HarmonyTopRetry()):
			}
			if !measure(retry) {
				return
			}
		}
	}
	for {
		batch, best, done := planner.Next(time.Now())
		if done && len(best) == 0 && wider != nil {
			planner, wider = wider, nil
			continue
		}
		if done || index >= 0 || (!full && p.opts.Count == 0 && len(best) > 0) {
			guests, valid := c.ruleWinners(b, measured, measure, full, explicit)
			if !valid {
				return
			}
			c.finishKeep(b, best, guests, full)
			c.releaseSleeping(b)
			return
		}
		next := make([]int, 0, len(batch))
		for _, tag := range batch {
			next = append(next, p.indices[tag])
		}
		if !measure(next) {
			return
		}
	}
}

func (c *controller) finishKeep(b *batch, best, guests []string, full bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.job != b || c.closed || c.revision != b.revision {
		return
	}
	k := c.keep
	p := k.plan
	live := make([]bool, len(k.kept))
	for _, tag := range guests {
		live[p.indices[tag]] = true
	}
	recovered := false
	for _, tag := range best {
		i := p.indices[tag]
		live[i] = true
		if !k.kept[i] {
			recovered = true
		}
	}
	for i := range live {
		if c.engine.out[i] != nil && c.keepGuestsLocked(b, i) {
			live[i] = true
		}
	}
	s := &c.state
	if len(best) == 0 && s.Active >= 0 {
		// Like the upstream selector, retain a fallback while the next round
		// is pending. No direct route is ever inserted on an exhausted pick.
		live[s.Active] = true
	}
	if s.Active >= 0 && s.Selected < 0 && c.settings.AutoMode != config.DefaultProxyFirst && len(best) > 0 {
		winner := p.indices[best[0]]
		current := s.Active
		if c.holdMemberLocked(b) && k.valid(current, s.Delays[current]) {
			live[current] = true
		} else if !live[current] || s.Delays[current] <= 0 || (c.engine.balance == nil &&
			c.fasterLocked(s.Delays[current], s.Delays[winner]) && c.settings.transferPlan().candidates == 0) {
			b.pick = reasonKeep
			if !c.chooseLocked(winner) {
				s.Code = selectorFailed
			}
			b.pick = noDetail
		}
	}
	c.parkLocked(live)
	if full || k.settled {
		k.kept = live
		target := p.opts.Count
		if target <= 0 {
			target = len(p.tags)
		}
		if recovered {
			k.misses = 0
		}
		now := time.Now()
		switch {
		case len(best) == 0:
			k.round++
			k.next = now.Add(monitoring.HarmonyTopRoundWait(k.round))
		case len(best) < target:
			k.round = 0
			if full || k.next.IsZero() || recovered {
				k.next = now.Add(monitoring.HarmonyTopRecheck(k.misses))
				k.misses++
			}
		default:
			k.round, k.misses = 0, 0
			if full || k.next.IsZero() {
				k.next = now.Add(time.Duration(p.opts.Refresh))
			}
		}
		k.settled = true
	}
}
