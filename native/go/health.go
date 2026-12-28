package main

import (
	"net/netip"
	"strings"
	"sync/atomic"
	"time"

	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/sagernet/sing-box/common/monitoring"
	"github.com/sagernet/sing-box/common/trafficcontrol"
)

// Only the selector at the end of the route observes destination failures.
// A failed site reached through an exit is not evidence against its entry.
type nodeHealth struct {
	*monitoring.HarmonyHealth
	indices   map[string]int
	dnsMember func() string
	regions   atomic.Pointer[regionChoice]
}

// Never put local destinations on a comparison route. The observer only
// sees host names, not full URLs, application payloads or credentials.
func publicHealthHost(host string) bool {
	if addr, err := netip.ParseAddr(host); err == nil {
		addr = addr.Unmap()
		return addr.IsGlobalUnicast() && !addr.IsPrivate() &&
			!sharedNetwork.Contains(addr) && !syntheticV4.Contains(addr)
	}
	return len(host) <= 253 && strings.Contains(host, ".") &&
		!strings.ContainsAny(host, ":/@%[]\\ \t\r\n") && !strings.HasSuffix(host, ".local") &&
		!strings.HasSuffix(host, ".lan") && !strings.HasSuffix(host, ".localhost") &&
		!strings.HasSuffix(host, ".home.arpa") && !strings.HasSuffix(host, ".internal")
}

var (
	sharedNetwork = netip.MustParsePrefix("100.64.0.0/10")
	syntheticV4   = netip.MustParsePrefix("198.18.0.0/15")
)

func (t *traffic) observeHealth(tag, host string, err error, lookup bool) {
	h := t.health.Load()
	if h == nil {
		return
	}
	host = strings.ToLower(strings.TrimSuffix(host, "."))
	if !publicHealthHost(host) {
		return
	}
	if lookup && tag == selectedTag {
		// The router reports the DNS detour's group tag. Only a single
		// resolved member can be blamed, never a distributed pool.
		tag = h.dnsMember()
	}
	if _, ok := h.indices[tag]; ok {
		h.Observe(tag, host, err, lookup)
	}
}

func (p *proxySet) carries(tag string) bool {
	return p.visitMemberFlows(tag, func(*trafficcontrol.TrackerMetadata) bool { return true })
}

func (p *proxySet) visitMemberFlows(tag string, visit func(*trafficcontrol.TrackerMetadata) bool) bool {
	if p.healthFlows == nil {
		return false
	}
	for _, row := range p.healthFlows.Connections() {
		if row.Outbound == tag && visit(row) {
			return true
		}
		var group *autoOutbound
		if row.Outbound == balanceTag || row.Outbound == chainBalanceTag {
			group = p.balance
		} else if strings.HasPrefix(row.Outbound, ruleTagPrefix) {
			for _, pool := range p.rulePools {
				if row.Outbound == pool.target {
					group = pool.live
					break
				}
			}
		}
		if group != nil {
			if assigned, ok := group.assigned.Load(row.ID); ok && assigned == tag && visit(row) {
				return true
			}
		}
	}
	return false
}

// Controller lock held. Detach the previous health window before a handoff
// or selection change. A late check cannot commit against a new session.
func (c *controller) resetHealthLocked() {
	if c.health == nil && (c.healthTarget == nil || c.engine.selector.Tag() != selectedTag) {
		return
	}
	if old := c.health; old != nil {
		c.healthTarget.CompareAndSwap(old, nil)
		c.health = nil
		old.Cancel()
		c.wg.Add(1)
		go func() { defer c.wg.Done(); old.Wait() }()
	}
	if c.closed {
		return
	}
	p := c.engine
	h := &nodeHealth{indices: make(map[string]int, len(p.out))}
	h.dnsMember = func() string {
		out := p.selector.Selected("tcp")
		if p.balance != nil && out == p.balance {
			if !p.balance.distributed() {
				if strategy, ok := p.balance.choice.Load().(interface{ Now() string }); ok {
					return strategy.Now()
				}
			}
			return ""
		}
		if out == nil {
			return ""
		}
		return out.Tag()
	}
	// A domain's exact rule isn't part of DialObserver. Intersect the
	// allowed members of all rules involving its actual transport.
	type scopes [2]uint64
	rules := make([]scopes, len(p.out))
	pinned := make([]bool, len(p.out))
	for _, pool := range p.rulePools {
		n := int(pool.ordinal)
		for _, i := range pool.members {
			rules[i][n/64] |= 1 << (n % 64)
			if len(pool.members) == 1 {
				pinned[i] = true
			}
		}
	}
	// The same member can serve both a manual pin and an automatic
	// group. Its flow cannot be disambiguated, so skip it altogether.
	fixed := c.settings.AutoMode == config.DefaultProxyFirst || c.state.Selected >= 0
	for i, out := range p.out {
		if out == nil || pinned[i] || (fixed && (i == c.state.Active || rules[i] == (scopes{}))) {
			continue
		}
		h.indices[out.Tag()] = i
	}
	if len(h.indices) == 0 {
		return
	}
	allowed := func(tag, other string) bool {
		j, ok := h.indices[other]
		if !ok {
			return false
		}
		a, b := rules[h.indices[tag]], rules[j]
		return a[0]&^b[0] == 0 && a[1]&^b[1] == 0
	}
	h.regions.Store(c.regions)
	comparable := func(tag, other string) bool {
		r := h.regions.Load()
		// A transport outside the main shortlist can only have been
		// reached by an independent rule. Its own intersection still applies.
		return allowed(tag, other) && (r.admits(h.indices[other]) || !r.admits(h.indices[tag]) && rules[h.indices[tag]] != (scopes{}))
	}
	h.HarmonyHealth = monitoring.NewHarmonyHealth(p.out, p.selector, c.settings.TestURL,
		time.Duration(c.settings.TimeoutMs)*time.Millisecond, p.carries, comparable, func(tag string, delay int) {
			c.healthResult(h, h.indices[tag], delay)
		})
	c.health = h
	if c.keep != nil && c.keep.settled {
		c.activeHealthLocked(c.keep.kept)
	}
	c.healthTarget.Store(h)
}

func (c *controller) activeHealthLocked(kept []bool) {
	if c.health != nil {
		active := make(map[string]struct{})
		for tag, i := range c.health.indices {
			if kept[i] {
				active[tag] = struct{}{}
			}
		}
		c.health.SetActive(active)
	}
}

// A successful return to automatic mode has already measured the group.
// Do not wait for another 10-minute cycle to start counting site failures.
func (c *controller) seedHealthLocked() {
	if c.health != nil {
		for tag, i := range c.health.indices {
			c.health.Seed(tag, c.state.Delays[i])
		}
	}
}

func (c *controller) healthResult(source *nodeHealth, i, delay int) {
	var dropped string
	at := time.Now()
	defer func() {
		if dropped != "" {
			c.engine.closeFailedFlows(dropped, at)
		}
	}()
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed || source != c.health ||
		(c.job != nil && c.job.manual && !c.job.applied) {
		return
	}
	if _, ok := source.indices[c.engine.out[i].Tag()]; !ok {
		return
	}
	if delay > 0 && len(c.failures) == len(c.state.Delays) {
		c.failures[i] = ""
	}
	if c.job != nil && c.state.Delays[i] == -2 {
		// The running batch joins this check. Preserve its result on
		// cancellation too, instead of resurrecting the former delay.
		c.job.previous.Delays[i] = delay
	}
	c.state.Delays[i] = delay
	if c.keep != nil {
		c.keep.note(i, delay)
	}
	if delay > 0 {
		return
	}
	if len(c.failures) == len(c.state.Delays) {
		c.failures[i] = "network"
	}
	if c.engine.balance != nil {
		c.engine.balance.forgetRecent(i)
	}
	// As in the upstream balancer, release the old member's flows only
	// after confirmation. Never close an entire selector or a new flow.
	dropped = c.engine.out[i].Tag()
	if c.job != nil && !c.job.speed {
		// Let the scan finish rather than treating its outstanding
		// measurements as failures or cancelling a user operation.
		if c.state.Active == i {
			c.job.trigger = triggerHealth
		}
		return
	}
	c.healthDecision = true
	defer func() { c.healthDecision = false }()
	c.updateRuleGroupsLocked()
	if c.state.Selected >= 0 || c.settings.AutoMode == config.DefaultProxyFirst {
		return // automatic rule members are independent of the pinned route
	}
	if c.state.Active == i && !c.state.Distributed && c.job == nil && (c.keep == nil || c.keep.settled) &&
		len(c.engine.rulePools) == 0 && !c.regionBlocked {
		// The upstream comparison proved this member failed the real
		// sites. Do not replace it with a pre-handoff latency sample.
		c.beginProbeLocked("auto", -1, nil, triggerHealth, c.startPathLocked(pathBusiness))
		return
	}
	if c.engine.balance != nil {
		c.updateBalanceLocked(nil)
	} else if c.state.Active == i {
		c.chooseHealthyLocked()
	}
	if c.job == nil && (c.keep != nil || c.state.Active == i) {
		c.probeReadyLocked(triggerHealth)
	}
}

func (c *controller) chooseHealthyLocked() {
	if c.state.Selected >= 0 || c.settings.AutoMode == config.DefaultProxyFirst {
		return
	}
	best := -1
	for j, d := range c.rankedDelaysLocked() {
		if d > 0 && (c.keep == nil || c.keep.valid(j, d)) && (best < 0 || d < c.state.Delays[best]) {
			best = j
		}
	}
	if best >= 0 && !c.chooseLocked(best) {
		c.state.Code = selectorFailed
	}
}

func (p *proxySet) closeFailedFlows(tag string, before time.Time) {
	p.visitMemberFlows(tag, func(row *trafficcontrol.TrackerMetadata) bool {
		if row.CreatedAt.Before(before) {
			if t := p.healthFlows.Connection(row.ID); t != nil {
				_ = t.Close()
			}
		}
		return false
	})
}
