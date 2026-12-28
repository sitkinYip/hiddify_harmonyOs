package main

import (
	"encoding/binary"
	"fmt"
	"time"

	"github.com/hiddify/hiddify-core/v2/config"
)

// Keep the journal's 16-byte stride. A legacy reader skips this impossible
// log level. Append codes only; old segments survive updates. No proxy tag,
// rule filter, endpoint or arbitrary text crosses the logging boundary.
const switchMarker = 0xff
const pathMarker = 0xfe
const (
	mainScope byte = iota
	chainScope
	firstRuleScope // plus the rule group's ordinal, in sorted filter order
)

type switchTrigger byte

const (
	triggerSchedule switchTrigger = iota
	triggerStart
	triggerNetwork
	triggerProvider
	triggerTest
	triggerManual
	triggerAuto
	triggerWake
	triggerRollback
	triggerHealth
	triggerInitial
	triggerRegion
)

var triggerNames = [...]string{
	triggerSchedule: "定时测速", triggerStart: "启动测速", triggerNetwork: "网络变化",
	triggerProvider: "前置代理就绪", triggerTest: "手动测速", triggerManual: "手选节点",
	triggerAuto: "恢复自动选择", triggerWake: "唤醒节点", triggerRollback: "撤销选择",
	triggerHealth: "业务复核未通过", triggerInitial: "启动",
	triggerRegion: "出口地区变化",
}

type switchReason byte

const (
	noDetail switchReason = iota
	reasonPinned
	reasonAutomatic
	reasonResponsive
	reasonLowerDelay
	reasonProbeFailed
	reasonRetryFailed
	reasonKeep
	reasonTransfer
	reasonJitter
	reasonOrder
	reasonStable
	reasonBalance
	reasonRule
	reasonHealth
)

var reasonNames = [...]string{
	reasonPinned: "使用手选节点", reasonAutomatic: "自动选择", reasonResponsive: "优先使用已测通的节点",
	reasonLowerDelay: "延迟更低", reasonProbeFailed: "当前节点探测失败", reasonRetryFailed: "当前节点复测失败",
	reasonKeep: "Keep Top 重新筛选", reasonTransfer: "按传输测试结果选优", reasonJitter: "按延迟和抖动选优",
	reasonOrder: "按订阅顺序选优", reasonStable: "保持稳定策略选优", reasonBalance: "按负载均衡策略分配",
	reasonRule: "规则组选优", reasonHealth: "业务复核未通过",
}

type switchRecord struct {
	scope    byte
	trigger  switchTrigger
	reason   switchReason
	from, to uint16 // one-based original profile ordinals, zero for a distributed group
}

// Keep the network reason numbers in sync with the ArkTS observer. The
// legacy command (0) and an explicit handoff (1) share a display label.
var pathReasons = [...]string{
	"网络切换", "网络切换", "同网重连", "链路变化", "网络重新验证", "持续断流", "多站点访问失败",
}

// Indexes are persisted. Do not reuse or reorder them.
var pathOutcomes = [...]struct{ key, label string }{
	{"start", "开始复核"},
	{"retry", "重试原线路"},
	{"retained", "保留原线路"},
	{"switched", "已切换线路"},
	{"unavailable", "未测通"},
	{"pinned", "保留手动选择"},
	{"balanced", "保持负载均衡"},
}

type pathRecord struct {
	scope, reason, outcome byte
	elapsedMS              uint32
}

// A path check is not a switch. Keep its queue separate and never pass
// caller text, a network identifier, or even a profile ordinal to the writer.
func (c *controller) logPathLocked(reason int, outcome string, elapsed time.Duration) {
	if c.engine == nil || c.engine.journal == nil || reason < 0 || reason >= len(pathReasons) ||
		elapsed < 0 || elapsed.Milliseconds() > 1<<32-1 {
		return
	}
	for i, result := range pathOutcomes {
		if result.key == outcome {
			event := pathRecord{c.switchScope(), byte(reason), byte(i), uint32(elapsed.Milliseconds())}
			select {
			case c.engine.journal.paths <- event:
			default:
			}
			return
		}
	}
}

func (w *logWriter) encodePath(buf []byte, event pathRecord) []byte {
	start := len(buf)
	buf = w.encode(buf, pathMarker, int(event.scope), int(event.reason), int(event.outcome))
	binary.LittleEndian.PutUint32(buf[start+12:], event.elapsedMS)
	return buf
}

func pathMessage(b []byte) string {
	if len(b) != recordBytes || b[8] != pathMarker || b[9] > chainScope ||
		int(b[10]) >= len(pathReasons) || int(b[11]) >= len(pathOutcomes) {
		return ""
	}
	group := "主组"
	if b[9] == chainScope {
		group = "第二组"
	}
	message := group + " · " + pathReasons[b[10]] + " · " + pathOutcomes[b[11]].label
	if ms := binary.LittleEndian.Uint32(b[12:]); ms > 0 {
		message += fmt.Sprintf(" · %d ms", ms)
	}
	return message
}

func (w *logWriter) pushSwitch(event switchRecord) {
	// Producers hold the controller lock. Never block routing on filesystem
	// pressure or on upstream trace traffic.
	select {
	case w.switches <- event:
	default:
	}
}

func (w *logWriter) encodeSwitch(buf []byte, event switchRecord) []byte {
	start := len(buf)
	buf = w.encode(buf, switchMarker, int(event.scope), int(event.trigger), int(event.reason))
	binary.LittleEndian.PutUint16(buf[start+12:], event.from)
	binary.LittleEndian.PutUint16(buf[start+14:], event.to)
	return buf
}

func nodeOrdinal(n uint16) string {
	if n == 0 {
		return "负载均衡"
	}
	return fmt.Sprintf("#%d", n)
}

func switchMessage(b []byte) string {
	scope, trigger, reason := b[9], switchTrigger(b[10]), switchReason(b[11])
	from, to := binary.LittleEndian.Uint16(b[12:]), binary.LittleEndian.Uint16(b[14:])
	if scope >= firstRuleScope+128 || int(trigger) >= len(triggerNames) || int(reason) >= len(reasonNames) ||
		from > maxNodes || to > maxNodes || from == to {
		return ""
	}
	group := "主组"
	if scope == chainScope {
		group = "第二组"
	} else if scope >= firstRuleScope {
		group = fmt.Sprintf("规则组 %d", scope-firstRuleScope+1)
	}
	var message string
	if trigger == triggerInitial {
		message = fmt.Sprintf("节点初选 · %s %s", group, nodeOrdinal(to))
	} else {
		message = fmt.Sprintf("节点切换 · %s %s → %s · %s", group, nodeOrdinal(from), nodeOrdinal(to), triggerNames[trigger])
	}
	if reason != noDetail {
		message += " · " + reasonNames[reason]
	}
	return message
}

func commandTrigger(op string, index int) switchTrigger {
	switch op {
	case "select":
		if index < 0 {
			return triggerAuto
		}
		return triggerManual
	case "test":
		return triggerTest
	case "wake":
		return triggerWake
	default:
		return triggerSchedule
	}
}

func (c *controller) switchScope() byte {
	if c.engine.secondary {
		return chainScope
	}
	return mainScope
}

func (c *controller) recordInitialLocked() {
	if c.engine.journal == nil || c.state.Active < 0 {
		return
	}
	reason := reasonAutomatic
	if c.state.Selected >= 0 {
		reason = reasonPinned
	}
	c.engine.journal.pushSwitch(switchRecord{scope: c.switchScope(), to: uint16(c.state.Active + 1),
		trigger: triggerInitial, reason: reason})
}

func (c *controller) recordRuleSwitchLocked(pool *rulePool, next uint16) {
	if pool.last != 0 && pool.last != next {
		trigger := triggerSchedule
		if c.healthDecision {
			trigger = triggerHealth
		} else if c.job != nil {
			trigger = c.job.trigger
		}
		c.engine.journal.pushSwitch(switchRecord{scope: firstRuleScope + pool.ordinal, trigger: trigger, reason: reasonRule,
			from: pool.last, to: next})
	}
	pool.last = next
}

// Called only after SelectOutbound succeeds, before replacing the old state.
// The balancer's scheduling reference is not a user-visible route change.
func (c *controller) recordSwitchLocked(next int, distributed bool) {
	if c.engine.journal == nil || c.state.Active < 0 || next < 0 {
		return
	}
	from, to := uint16(c.state.Active+1), uint16(next+1)
	if c.state.Distributed {
		from = 0
	}
	if distributed {
		to = 0
	}
	if from == to {
		return
	}
	trigger, reason := c.switchCause(distributed)
	c.engine.journal.pushSwitch(switchRecord{scope: c.switchScope(), trigger: trigger, reason: reason, from: from, to: to})
}

func (c *controller) switchCause(distributed bool) (switchTrigger, switchReason) {
	b := c.job
	switch {
	case c.healthDecision:
		return triggerHealth, noDetail
	case b == nil: // rollback cancels the active batch before restoring the old route
		return triggerRollback, noDetail
	case b.manual && !b.applied:
		return b.trigger, noDetail
	case distributed:
		return b.trigger, reasonBalance
	case b.trigger == triggerHealth:
		return triggerHealth, noDetail
	case b.pick != noDetail:
		return b.trigger, b.pick
	}
	current := c.state.Active
	switch {
	case c.state.Delays[current] == -1:
		if b.activeFailure != noDetail {
			return b.trigger, b.activeFailure
		}
		return b.trigger, reasonProbeFailed
	case c.state.Delays[current] <= 0:
		return b.trigger, reasonResponsive
	case c.settings.preferFirst():
		return b.trigger, reasonOrder
	case c.settings.jitterWeight() > 0:
		return b.trigger, reasonJitter
	case c.settings.AutoMode == config.DefaultProxyStable:
		return b.trigger, reasonStable
	default:
		return b.trigger, reasonLowerDelay
	}
}
