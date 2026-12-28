package main

import (
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/sagernet/sing-box/common/monitoring"
	"github.com/sagernet/sing-box/option"
)

const (
	fragmentTag   = "hdy-direct-fragment"
	ruleTagPrefix = "hdy-rule-"
)

type ruleChoice struct{ Filter, Mode, Node string }
type rulePool struct {
	target  string
	members []int
	options *option.BalancerOutboundOptions
	live    *autoOutbound
	ordinal byte   // sorted rule filter index, at most 128 groups
	last    uint16 // one-based ordinal of the single selected member, zero until first measurement
}

// Use the same expression in ArkUI previews and the real selector. The UI
// passes only display names; the core does not return names or credentials.
func rulePreview(q request) status {
	result := emptyStatus(0)
	if len(q.Sites) > maxNodes || len(q.Query) > 512 {
		return result.withCode(badRequest)
	}
	re, err := regexp.Compile("(?i)" + strings.TrimSpace(q.Query))
	if err != nil {
		return result.withCode(badRequest)
	}
	for i, name := range q.Sites {
		if re.MatchString(config.ChainTagDisplay(name)) {
			result.Members = append(result.Members, i)
		}
	}
	return result
}

func (s settings) ruleFilters() []string {
	if s.ChainStatus == config.ChainStatusExtraSecurity {
		return nil
	}
	var filters []string
	for _, r := range s.Rules {
		filter := strings.TrimSpace(r.ProxyFilter)
		if r.Enabled && r.Outbound == "proxy" && filter != "" && !slices.Contains(filters, filter) {
			filters = append(filters, filter)
		}
	}
	slices.Sort(filters)
	return filters
}

// Stable synthetic tags keep rule text and proxy names out of core logs.
// A missing member after subscription refresh falls back to the group's
// automatic pick. No match and extra-security chains use the main selector.
func (s settings) makeRulePools(nodes []option.Outbound, blocked []bool) map[string]*rulePool {
	groups := map[string]*rulePool{}
	for n, filter := range s.ruleFilters() {
		re, err := regexp.Compile("(?i)" + filter)
		if err != nil {
			continue
		}
		var choice ruleChoice
		for _, c := range s.RuleChoices {
			if c.Filter == filter {
				choice = c
				break
			}
		}
		p := &rulePool{ordinal: byte(n)}
		var tags []string
		for i, node := range nodes {
			if blocked[i] || !re.MatchString(config.ChainTagDisplay(node.Tag)) {
				continue
			}
			p.members = append(p.members, i)
			tags = append(tags, nodeTag(i))
			if choice.Mode == "node" && node.Tag == choice.Node {
				p.members = []int{i}
				tags = []string{nodeTag(i)}
				break
			}
		}
		if len(tags) == 0 {
			continue
		}
		p.target = tags[0]
		if len(tags) > 1 && !(s.AutoMode == config.DefaultProxyFirst && choice.Mode == "") {
			p.target = ruleTagPrefix + strconv.Itoa(n)
			p.options = config.HarmonyRuleBalance(s.AutoMode, s.BalancerStrategy, choice.Mode, tags)
		} else {
			p.members = p.members[:1]
		}
		groups[filter] = p
	}
	return groups
}

func (c *controller) updateRuleGroupsLocked() {
	if len(c.engine.rulePools) == 0 {
		return
	}
	history := c.settings.scoreHistory(c.visibleDelaysLocked(), c.jitters, nil)
	for _, pool := range c.engine.rulePools {
		if pool.live == nil {
			continue
		}
		winner, err := pool.live.update(c.engine.out, history)
		if err != nil {
			c.state.Code = selectorFailed
		} else if c.engine.journal != nil && winner >= 0 && !pool.live.distributed() {
			c.recordRuleSwitchLocked(pool, uint16(winner+1))
		}
	}
}

// Give each named pool its own shortlist, sharing samples and the existing
// cancellable probe budget. A small or country-constrained main shortlist
// must not put every member of another rule's group to sleep.
func (c *controller) ruleWinners(b *batch, measured map[int]bool, measure func([]int) bool, full, explicit bool) ([]string, bool) {
	if len(c.engine.rulePools) == 0 {
		return nil, true
	}
	var chosen []string
	k := c.keep
	for _, pool := range c.engine.rulePools {
		if len(pool.members) == 1 {
			i := pool.members[0]
			if !measured[i] && b.index < 0 && !measure([]int{i}) {
				return nil, false
			}
			chosen = append(chosen, nodeTag(i))
			continue
		}
		opts := k.plan.opts
		if opts.Count <= 0 {
			opts.Count = config.HarmonyRuleKeep
		}
		opts.Countries = nil
		if explicit {
			opts.Quick = false
			opts.FirstFound = false
		}
		opts.Batch = min(10, opts.Count)
		tags := pool.options.Outbounds
		plan := monitoring.NewHarmonyTop(opts, tags, !full, false)
		c.mu.Lock()
		if c.job != b || c.closed || c.revision != b.revision {
			c.mu.Unlock()
			return nil, false
		}
		for _, i := range pool.members {
			h := k.history[i]
			plan.Seed(nodeTag(i), "", h.delay, h.good, h.when)
			if measured[i] || b.index >= 0 && k.kept[i] {
				plan.Measured(nodeTag(i), h.delay)
			}
		}
		c.mu.Unlock()
		for {
			batch, best, done := plan.Next(time.Now())
			if done || b.index >= 0 {
				if len(best) == 0 {
					best = tags[:1]
				}
				chosen = append(chosen, best...)
				break
			}
			var next []int
			for _, tag := range batch {
				next = append(next, k.plan.indices[tag])
			}
			if len(next) == 0 || !measure(next) {
				return nil, false
			}
			c.mu.Lock()
			if c.job != b || c.closed || c.revision != b.revision {
				c.mu.Unlock()
				return nil, false
			}
			for _, i := range next {
				plan.Measured(nodeTag(i), k.history[i].delay)
			}
			c.mu.Unlock()
		}
	}
	return chosen, true
}
