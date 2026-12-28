package main

const regionBlockTag = "hdy-region-block"

// The foreground owner can recover an extension which disappeared without
// a final event. Report only the active ordinal and an optional two-byte
// country hint, never an address, profile ID or the full list of members.
func (c *controller) regionHint() (uint64, uint64) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed || c.regionBlocked || c.regions == nil || c.state.Selected >= 0 {
		return 0, 0
	}
	i := c.state.Active
	if c.state.Distributed {
		i = c.engine.balance.recent()
	}
	if i < 0 || i >= len(c.regions.codes) || !c.regions.admits(i) {
		return 0, 0
	}
	var country uint64
	if cc := c.regions.codes[i]; len(cc) == 2 {
		country = uint64(cc[0])<<8 | uint64(cc[1])
	}
	return uint64(i + 1), country
}

// Region policy applies to the main automatic selector. Do not remove the
// other transports: explicit pins, second hops and rule pools own their routes.
type regionChoice struct {
	codes   []string
	allowed map[string]bool
	same    bool
}

func (s settings) validRegions() bool {
	if len(s.AutoRegions) > 676 {
		return false
	}
	for _, code := range s.AutoRegions {
		if code == "" || countryField(code) != code {
			return false
		}
	}
	return true
}

func (s settings) regionChoice(n int) *regionChoice {
	if s.Serverless || len(s.AutoRegions) == 0 && !s.PreferSameRegion {
		return nil
	}
	r := &regionChoice{codes: make([]string, n), same: s.PreferSameRegion}
	if s.KeepTop != nil && len(s.KeepTop.Regions) == n {
		for i, code := range s.KeepTop.Regions {
			r.codes[i] = countryField(code)
		}
	}
	s.copyRegionHints(r.codes)
	if len(s.AutoRegions) != 0 {
		r.allowed = make(map[string]bool, len(s.AutoRegions))
		for _, code := range s.AutoRegions {
			r.allowed[code] = true
		}
	}
	return r
}

// Reuse verified exits only across an in-place reconfiguration of the same
// subscription revision. Never promote a label guess to an observation.
func (s settings) copyRegionHints(dst []string) {
	if s.KeepTop != nil && len(s.KeepTop.Observed) == len(dst) {
		for i, cc := range s.KeepTop.Observed {
			if cc != "" {
				dst[i] = cc
			}
		}
	}
}

func (c *controller) readExitsLocked(dst []string) {
	if c.revision == 0 {
		c.settings.copyRegionHints(dst)
	}
	if c.inspection == nil {
		return
	}
	c.inspection.mu.Lock()
	defer c.inspection.mu.Unlock()
	for i, entry := range c.inspection.entries {
		if cc := countryField(entry.Exit.Country); cc != "" && i >= 0 && i < len(dst) {
			dst[i] = cc
		}
	}
}

func (r *regionChoice) admits(i int) bool {
	return r == nil || r.allowed == nil || i >= 0 && i < len(r.codes) && r.allowed[r.codes[i]]
}

func (r *regionChoice) preferred(active int) string {
	if r == nil || !r.same || active < 0 || active >= len(r.codes) || !r.admits(active) {
		return ""
	}
	return r.codes[active]
}

// Snapshot the evidence once per scan, in the same index space as the
// immutable profile. No network requests, no persisted exit information.
func (c *controller) refreshRegionsLocked() {
	if c.state.Active < 0 || c.engine.secondary {
		return
	}
	c.regions = c.settings.regionChoice(len(c.engine.out))
	if c.regions != nil {
		c.keepCountriesLocked(c.regions.codes)
	}
	if c.health != nil {
		c.health.regions.Store(c.regions)
	}
	c.guardRegionLocked()
}

// When a user-initiated lookup disproves the label, do not leave a stale
// selection or hash ring in use while waiting for a replacement. Only the
// main selector is paused. Existing streams, rules and manual pins are intact.
func (c *controller) guardRegionLocked() {
	if c.regions == nil || c.regions.allowed == nil || c.state.Selected >= 0 || c.regionBlocked {
		return
	}
	disallowed := !c.regions.admits(c.state.Active)
	if group := c.engine.balance; group != nil && c.engine.keep != nil && c.engine.selector.Selected("tcp") == group {
		for _, tag := range group.regionTags {
			if i, ok := c.engine.keep.indices[tag]; ok && !c.regions.admits(i) {
				disallowed = true
				break
			}
		}
	}
	if disallowed {
		c.regionBlocked = c.engine.selector.SelectOutbound(regionBlockTag)
	}
}

func (c *controller) refreshInspectedRegion() {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed || c.regions == nil {
		return
	}
	c.refreshRegionsLocked()
	if c.regionBlocked && c.job == nil {
		c.probeReadyLocked(triggerRegion)
	}
}

func (c *controller) regionAvailableLocked() bool {
	if c.regions == nil || c.regions.allowed == nil {
		return true
	}
	for i, out := range c.engine.out {
		if out != nil && c.regions.admits(i) && (c.keep == nil || c.keep.plan.eligible(i)) {
			return true
		}
	}
	return false
}

// Rank a copy, never the shared measurements used by the rule groups or UI.
// Pending same-region tests count only while deciding whether to wait for
// them. Once the whole region fails the next successful member is eligible.
func (c *controller) regionDelaysLocked(values []int, wait bool) []int {
	r := c.rankingRegionLocked()
	if r == nil {
		return values
	}
	preferred := r.preferred(c.state.Active)
	same := false
	if preferred != "" {
		for i, d := range values {
			if r.codes[i] == preferred && (d > 0 || wait && d == -2) {
				same = true
				break
			}
		}
	}
	// All consumers finish under the controller lock. Reuse the storage
	// across the thousands of replies a large subscription can produce.
	c.rankScratch = append(c.rankScratch[:0], values...)
	f := c.rankScratch
	for i := range f {
		if !r.admits(i) || same && r.codes[i] != preferred {
			f[i] = -1
		}
	}
	return f
}

func (c *controller) rankedDelaysLocked() []int {
	return c.regionDelaysLocked(c.visibleDelaysLocked(), false)
}

// A Keep Top slot must not be consumed by an out-of-region guest. Start
// with a local pick. Reuse its measurements if a wider pick becomes necessary.
func (c *controller) regionTagsLocked(tags []string, local bool) []string {
	r := c.rankingRegionLocked()
	if r == nil {
		return tags
	}
	want := r.preferred(c.state.Active)
	result := make([]string, 0, len(tags))
	for _, tag := range tags {
		i := c.keep.plan.indices[tag]
		if r.admits(i) && (!local || want == "" || r.codes[i] == want) {
			result = append(result, tag)
		}
	}
	return result
}
