package main

import (
	"crypto/sha256"
	"encoding/json"
	"github.com/v7lthronyx1/filternet/pkg/filternet"
	"runtime/debug"
	"slices"
	"sync"
	"time"
)

type request struct {
	Speed                    *speedPlan
	Target, Process, Network string
	Port                     int
	Op                       string
	Index                    int
	Content, Dir, Settings   string
	Query, ID                string
	Offset, Limit            int
	Sites                    []string
	Matches                  map[string]bool
	Hidden, Secondary        bool
}

type status struct {
	Memory      *trimReport     `json:"memory,omitempty"`
	Observed    []string        `json:"observed,omitempty"`
	Report      *reportProgress `json:"report,omitempty"`
	Share       *shareReply     `json:"share,omitempty"`
	Fetch       *profileReply   `json:"fetch,omitempty"`
	Usage       []int64         `json:"usage,omitempty"`
	Invalid     []int           `json:"invalid,omitempty"`
	Upgrades    []int           `json:"upgrades,omitempty"`
	Document    string          `json:"document,omitempty"`
	VPN         []vpnHint       `json:"vpn,omitempty"`
	Journal     *logPage        `json:"journal,omitempty"`
	Archive     []byte          `json:"archive,omitempty"`
	Members     []int           `json:"members,omitempty"`
	Sleeping    []int           `json:"sleeping,omitempty"`
	Excluded    []int           `json:"excluded,omitempty"`
	Route       *routeResult    `json:"route,omitempty"`
	Check       *checkReport    `json:"check,omitempty"`
	Direct      string          `json:"direct,omitempty"`
	Connections *connectionPage `json:"connections,omitempty"`
	Meta        *nodeMeta       `json:"meta,omitempty"`
	Code        int             `json:"code"`
	Provider    string          `json:"provider,omitempty"`
	DeepSearch  bool            `json:"deepSearch,omitempty"`
	Selected    int             `json:"selected"`
	Active      int             `json:"active"`
	Recent      int             `json:"recent"`
	Distributed bool            `json:"distributed"`
	Delays      []int           `json:"delays"`
	Downloads   []int           `json:"downloads"`
	Uploads     []int           `json:"uploads"`
	Testing     bool            `json:"testing"`
	Delay       int             `json:"delay,omitempty"`
}

func emptyStatus(n int) status {
	return status{Selected: -1, Active: -1, Recent: -1, Delays: make([]int, n), Downloads: make([]int, n), Uploads: make([]int, n)}
}
func (s status) clone() status {
	s.Sleeping = slices.Clone(s.Sleeping)
	s.Excluded = slices.Clone(s.Excluded)
	s.Invalid = slices.Clone(s.Invalid)
	s.Delays = slices.Clone(s.Delays)
	s.Downloads = slices.Clone(s.Downloads)
	s.Uploads = slices.Clone(s.Uploads)
	return s
}
func (s status) withCode(code int) status { s.Code = code; return s }

type trimReport struct {
	Before goMemory `json:"before"`
	After  goMemory `json:"after"`
}

// This private command runs on the NAPI worker, never on the ArkTS main
// thread. Only idle transports may be closed. In particular, the upstream
// network.ReleaseMemory path resets active connections and the default route.
func trimForPressure(level int) status {
	if level != 1 && level != 2 {
		return status{Code: badRequest}
	}
	if !lifecycle.TryLock() {
		return status{Code: busy}
	}
	report := new(trimReport)
	if !func() bool {
		defer lifecycle.Unlock()
		if active == nil || active.running == nil {
			return false
		}
		report.Before = memoryCounters()
		active.running.Instance().Box().CloseIdleConnections()
		return true
	}() {
		return status{Code: notConnected}
	}
	// Never hold the session lock over a collection. The Go runtime is
	// process-wide, and this portion needs no references to the session.
	debug.FreeOSMemory()
	report.After = memoryCounters()
	return status{Memory: report}
}

// Set by Build-Core.ps1 only after checking the upstream checkout.
var coreRevision string

func command(raw string) (response status) {
	defer func() {
		if recover() != nil {
			response = emptyStatus(0).withCode(internalFailure)
		}
	}()
	q := request{Index: -1}
	if json.Unmarshal([]byte(raw), &q) != nil || q.Index < -1 || len(q.Content) > 8<<20 {
		return emptyStatus(0).withCode(badRequest)
	}
	switch q.Op {
	case "memoryPressure":
		return trimForPressure(q.Index)
	case "reportStart":
		if networkReports.start(q.ID, q.Query, q.Dir, filternet.Run) {
			return status{}
		}
		return status{Code: badRequest}
	case "reportStatus", "reportCancel":
		value, err := networkReports.take(q.ID, q.Op == "reportCancel")
		if err != nil {
			return status{Code: badRequest}
		}
		return status{Report: &value}
	case "coreVersion":
		return status{Document: coreRevision}
	case "profileKey", "profileEncode", "profileDecode", "profileSeal":
		return profileProtection(q)
	case "editDocument":
		return editDocument(q)
	case "profileFetch":
		return profileFetch(q)
	case "profileFetchCancel":
		return cancelProfileFetch(q.ID)
	case "vpnNeeds":
		lifecycle.Lock()
		defer lifecycle.Unlock()
		if active == nil || active.running == nil || active.proxies == nil {
			return emptyStatus(0).withCode(notConnected)
		}
		r := emptyStatus(0)
		r.VPN = vpnNeeds(active.running.Instance().Context(), active.proxies.endpoints, active.proxies.logins)
		return r
	case "logOpen", "logGet", "logSet", "logClear", "logArchive", "logDismiss":
		return journalCommand(q)
	case "ruleMatches":
		return rulePreview(q)
	case "routeTest":
		return routeCommand(q)
	case "directStart", "directStatus", "directCancel", "networkCheck", "leakCheck", "torrentCheck", "checkStatus", "checkCancel":
		return checkCommand(q)
	case "connections", "closeConnection":
		return connectionCommand(q)
	case "metadata", "locate", "services", "inspectStatus", "inspectCancel", "hopTest":
		return metadataCommand(q)
	case "reload":
		return emptyStatus(0).withCode(guarded(func() int { return reloadPolicy(q.Settings) }))
	}
	var live *controller
	chainOp := false
	switch q.Op {
	case "chainCardStatus":
		chainOp = true
		q.Op = "cardStatus"
	case "chainStatus", "chainSelect", "chainTest", "chainSpeed", "chainClearSpeed", "chainCancel", "chainRollback":
		chainOp = true
		q.Op = map[string]string{"chainStatus": "status", "chainSelect": "select", "chainTest": "test", "chainSpeed": "speed", "chainClearSpeed": "clearSpeed", "chainCancel": "cancel", "chainRollback": "rollback"}[q.Op]
	}
	// Never keep the lifecycle lock during a probe or selection.
	func() {
		lifecycle.Lock()
		defer lifecycle.Unlock()
		if chainOp {
			if active != nil && active.proxies != nil {
				live = active.proxies.chain
			}
			if live == nil {
				response = emptyStatus(0).withCode(notConnected)
			}
			return
		}
		if active != nil {
			live = active.nodes
		}
		if live == nil {
			if q.Op == "cardStatus" {
				response = emptyStatus(0).withCode(notConnected)
			} else {
				response = offlineCommand(q)
			}
		}
	}()
	if live != nil {
		return live.execute(q)
	}
	return
}

// Resolve the same displayed member for the full node page and the launcher.
// A distributed group has no single active member before traffic is routed.
func (c *controller) displayMemberLocked(reply *status, delays []int) int {
	if !reply.Distributed {
		return reply.Active
	}
	reply.Active, reply.Recent = -1, -1
	if !c.closed && reply.Selected < 0 && c.engine != nil && c.engine.balance != nil {
		recent := c.engine.balance.recent()
		if recent >= 0 && recent < len(delays) && delays[recent] != -1 {
			reply.Recent = recent
		}
	}
	return reply.Recent
}

// Background card updates must not clone the subscription's measurement
// tables, copy closed trackers or trigger a pending provider probe.
func (c *controller) cardStatusLocked(q request) status {
	if c.closed || c.engine == nil {
		return emptyStatus(0).withCode(notConnected)
	}
	if q.Index != -1 || q.Content != "" {
		return emptyStatus(0).withCode(badRequest)
	}
	reply := status{Code: c.state.Code, Selected: c.state.Selected, Active: c.state.Active,
		Recent: -1, Distributed: c.state.Distributed}
	if c.regionBlocked && !c.state.Testing {
		reply.Code = regionUnavailable
	}
	i := c.displayMemberLocked(&reply, c.state.Delays)
	if i >= 0 && i < len(c.state.Delays) {
		reply.Delay = max(0, c.state.Delays[i])
	}
	return reply
}

func (c *controller) execute(q request) (reply status) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if q.Op == "cardStatus" {
		return c.cardStatusLocked(q)
	}
	defer func() {
		if q.Op == "status" && !c.closed && c.engine != nil {
			if c.regionBlocked && !reply.Testing {
				reply.Code = regionUnavailable
			}
			reply.Usage = c.engine.nodeUsage()
			reply.Invalid = invalidNodes(c.engine)
			reply.Upgrades = c.upgrades()
		}
		c.displayMemberLocked(&reply, reply.Delays)
	}()
	if c.closed {
		return c.state.clone().withCode(notConnected)
	}
	if q.Content != "" {
		return c.state.clone().withCode(badRequest)
	}
	index := q.Index
	c.state.Provider = c.engine.providerStatus()
	c.state.DeepSearch = c.engine.canRetryProvider()
	switch q.Op {
	case "providerSearch":
		if index != -1 || !c.settings.usesProvider() || c.settings.fixedProvider() {
			return emptyStatus(0).withCode(unsupportedMode)
		}
		return emptyStatus(0).withCode(c.engine.retryProvider())
	case "select", "rollback", "test", "speed", "wake":
		if c.settings.usesProvider() && !c.settings.fixedProvider() && c.state.Provider != "ready" {
			return c.state.clone().withCode(unreachable)
		}
	}
	switch q.Op {
	case "regionSnapshot":
		exits := make([]string, len(c.engine.out))
		c.readExitsLocked(exits)
		index := c.state.Active
		if c.state.Distributed {
			if latest := c.engine.balance.recent(); latest >= 0 {
				index = latest
			}
		}
		return status{Active: index, Observed: exits}
	case "clearSpeed":
		if c.job != nil {
			return c.state.clone().withCode(busy)
		}
		clear(c.state.Uploads)
		clear(c.state.Downloads)
	case "wake":
		return c.wakeLocked(q.Index)
	case "status":
		if c.awaitProvider && c.state.Provider == "ready" && c.job == nil {
			c.probeReadyLocked(triggerProvider)
		}
	case "cancel":
		c.cancelLocked()
		c.scheduleLocked()
	case "rollback":
		if !time.Now().Before(c.back.expires) {
			return c.state.clone().withCode(notConnected)
		}
		c.cancelLocked()
		if !c.routeLocked(c.back.active, c.back.balanced) {
			return c.state.clone().withCode(selectorFailed)
		}
		c.state.Selected = c.back.selected
		c.guardRegionLocked()
		c.resetHealthLocked()
		c.seedHealthLocked()
		c.back = selection{}
		c.scheduleLocked()
	case "network":
		if index < -1 || index > pathStall {
			return c.state.clone().withCode(badRequest)
		}
		c.networkLocked(max(0, index))
	case "select", "test", "speed":
		if q.Op == "select" && index < 0 {
			c.refreshRegionsLocked()
			if !c.regionAvailableLocked() {
				return c.state.clone().withCode(regionUnavailable)
			}
		}
		if index >= len(c.state.Delays) {
			return c.state.clone().withCode(missingNode)
		}
		if index >= 0 && slices.Contains(c.state.Excluded, index) {
			return c.state.clone().withCode(missingNode)
		}
		if q.Op == "select" && index >= 0 && c.engine.out[index] == nil {
			return c.state.clone().withCode(chainLoop)
		}
		if q.Op != "select" && c.job != nil && c.job.manual && !c.job.applied {
			return c.state.clone().withCode(busy)
		}
		if q.Op == "speed" && !q.Speed.valid(index, len(c.state.Delays)) {
			return c.state.clone().withCode(badRequest)
		}
		b := c.beginCommandLocked(q.Op, index, q.Speed)
		if q.Op == "select" {
			deadline := time.NewTimer(9 * time.Second)
			defer deadline.Stop()
			c.mu.Unlock()
			var code int
			select {
			case code = <-b.done:
			case <-deadline.C:
				code = unreachable
			}
			c.mu.Lock()
			if code == unreachable && b.applied {
				code = ok
			}
			if code != ok && c.job == b {
				c.cancelLocked()
				c.scheduleLocked()
			}
			return c.state.clone().withCode(code)
		}
	default:
		return c.state.clone().withCode(badRequest)
	}
	return c.state.clone()
}

// Keep only the most recent profile's numeric results between offline runs.
// The daemon and every credential-bearing outbound are released on completion.
var offline *controller
var offlineDigest [32]byte
var offlineGate sync.Mutex

// Called with lifecycle held. Cancellation is immediate even during a build.
func cancelOffline() {
	if offline == nil {
		return
	}
	c := offline
	c.mu.Lock()
	c.closed = true
	c.cancelLocked()
	c.state.Testing = false
	c.mu.Unlock()
}

func offlineCommand(q request) status {
	state := emptyStatus(0)
	if q.Op == "cancel" {
		cancelOffline()
	}
	if offline != nil {
		offline.mu.Lock()
		if q.Op == "clearSpeed" && !offline.state.Testing {
			clear(offline.state.Downloads)
			clear(offline.state.Uploads)
		}
		state = offline.state.clone()
		offline.mu.Unlock()
	}
	switch q.Op {
	case "clearSpeed":
		if state.Testing {
			return state.withCode(busy)
		}
		return emptyStatus(0)
	case "status", "cancel":
		return state
	case "test", "speed":
	default:
		return state.withCode(notConnected)
	}
	if q.Content == "" {
		return state.withCode(notConnected)
	}
	if !validDir(q.Dir) {
		return state.withCode(badDirectory)
	}
	s, valid := readSettings(q.Settings)
	if !valid {
		return state.withCode(badRequest)
	}
	if s.usesProvider() {
		if code := s.validateProvider(); code != ok {
			return state.withCode(code)
		}
	}
	// A different detour, DNS/TLS policy or test endpoint changes the path
	// even when the primary profile did not change.
	digest := sha256.New()
	digest.Write([]byte(q.Content))
	digest.Write([]byte{0})
	digest.Write([]byte(q.Settings))
	key := [sha256.Size]byte(digest.Sum(nil))
	if state.Testing {
		return state.withCode(busy)
	}
	if offlineDigest != key {
		state = emptyStatus(0)
	}
	state.Code = ok
	state.Testing = true
	c := newController(s, 0)
	c.state = state.clone()
	offline, offlineDigest = c, key
	go c.runOffline(q)
	return state
}

// Only an explicitly requested test may start a consented front hop.
func (c *controller) waitForEntry(p *proxySet, deadline time.Time) int {
	for time.Now().Before(deadline) {
		c.mu.Lock()
		closed := c.closed
		c.mu.Unlock()
		if closed {
			return notConnected
		}
		switch p.providerStatus() {
		case "ready":
			return ok
		case "failed", "":
			return unreachable
		}
		time.Sleep(100 * time.Millisecond)
	}
	return unreachable
}

func (c *controller) runOffline(q request) {
	// Only one ephemeral service at a time, even across a rapid cancel/start.
	offlineGate.Lock()
	defer offlineGate.Unlock()
	defer func() {
		code := ok
		if recover() != nil {
			code = internalFailure
		}
		c.mu.Lock()
		c.engine = nil
		c.settings.ChainContent = ""
		c.settings.Provider = providerConfiguration{}
		c.state.Testing = false
		if code != ok {
			c.state.Code = code
		}
		c.mu.Unlock()
	}()
	c.mu.Lock()
	closed := c.closed
	c.mu.Unlock()
	if closed {
		return
	}
	nodes, code := parseNodes(q.Content)
	if code == ok && q.Index >= len(nodes) {
		code = missingNode
	}
	if code == ok && q.Op == "speed" && !q.Speed.valid(q.Index, len(nodes)) {
		code = badRequest
	}
	var s *session
	if code == ok {
		options := c.settings
		// With a shared exit a node test measures just the entry, as it
		// does online. Do not initialize a second provider for that.
		if options.fixedProvider() {
			options.ChainStatus, options.ChainMode = "off", "profile"
			options.Provider = providerConfiguration{}
		}
		s, code = startProxy(-1, nodes, q.Dir, options, 0)
		if s != nil {
			defer s.close()
			if options.usesProvider() {
				code = c.waitForEntry(s.proxies, time.Now().Add(60*time.Second))
			}
		}
	}
	c.mu.Lock()
	if c.closed || code != ok {
		c.state.Code = code
		c.mu.Unlock()
		return
	}
	if len(c.state.Delays) != len(nodes) {
		c.state = emptyStatus(len(nodes))
	}
	c.engine = s.proxies
	c.setupKeepTopLocked()
	c.beginCommandLocked(q.Op, q.Index, q.Speed)
	c.mu.Unlock()
	c.wg.Wait()
}
