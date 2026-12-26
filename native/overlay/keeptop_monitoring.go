// Build overlay for the pinned sing-box fork. No additional checker runs.
// ArkTS controls the VPN lifecycle; the HarmonyOS probe controller supplies
// its one stream of samples to the upstream Keep Top planner.
package monitoring

import (
	"time"

	"github.com/sagernet/sing-box/option"
)

// HarmonyTop is local to one pick. The planner never sees credentials,
// real labels, addresses or anything other than internal member tags.
type HarmonyTop struct {
	plan  topPlanInput
	state keepTopState
}

func NewHarmonyTop(opts option.KeepTopOptions, tags []string, fill, refresh bool) *HarmonyTop {
	b := opts.Batch
	if b == 0 {
		b = keepTopBatchDefault
	}
	h := &HarmonyTop{plan: topPlanInput{
		tags: tags, pings: make(map[string]*topPing, len(tags)), pick: 1, count: opts.Count,
		batch: b, countries: opts.Countries, quick: opts.Quick, fill: fill,
		firstFound: opts.FirstFound, firstFoundCount: opts.FirstFoundCount,
	}}
	if refresh {
		h.plan.retry = keepTopRefresh(&opts)
	}
	h.state.options = &opts
	return h
}

// Seed provides a ranking hint only; it can never count as a successful
// measurement for this pick. Zero indicates a member with no history.
func (h *HarmonyTop) Seed(tag, country string, delay, good int, when int64) {
	if delay < 0 {
		delay = int(timeoutPing)
	}
	h.plan.pings[tag] = &topPing{Delay: int32(delay), Good: int32(good), Time: when, Country: country}
}
func (h *HarmonyTop) Measured(tag string, delay int) {
	p := h.plan.pings[tag]
	if p == nil {
		// A fixed detour is never one of the candidates of this pick.
		return
	}
	p.pick = h.plan.pick
	p.Delay = timeoutPing
	if delay > 0 {
		p.Delay = h.state.keepTopDelay(int32(delay))
	}
}
func (h *HarmonyTop) Next(now time.Time) (batch, best []string, done bool) {
	h.plan.now = now
	stage := planKeepTop(h.plan)
	// A failed probe in an earlier batch may leave just one vacancy. Ask
	// for no more candidates than the number of successful answers needed.
	if h.plan.firstFound && h.plan.count > 0 && len(stage.batch) > 0 {
		needed := h.plan.firstFoundTarget()
		for _, p := range h.plan.pings {
			if p.pick == h.plan.pick && pingAlive(p.Delay) && !outsideCountries(h.plan.countries, p.Country, true) {
				needed--
			}
		}
		if needed > 0 {
			stage.batch = stage.batch[:min(len(stage.batch), needed)]
		}
	} else if h.plan.fill && h.plan.count > stage.best {
		stage.batch = stage.batch[:min(len(stage.batch), h.plan.count-stage.best)]
	}
	return stage.batch, stage.load[:stage.best], stage.final || stage.exhausted
}
func HarmonyTopRecheck(attempt int) time.Duration   { return keepTopRecheckWait(attempt) }
func HarmonyTopRetry() time.Duration                { return keepTopRetestAfter }
func HarmonyTopRoundWait(attempt int) time.Duration { return keepTopRoundWait(attempt) }
