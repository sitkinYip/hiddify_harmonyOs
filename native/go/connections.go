package main

import (
	"cmp"
	"encoding/json"
	"net"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/gofrs/uuid/v5"
	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/sagernet/sing-box/common/trafficcontrol"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/common"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
)

// The daemon already installs this tracker before starting its TUN. There is
// no need for an extra listener or API server. It takes its metadata copy
// before our balancer selects a member. Bind that decision to the exact
// tracker, never to the most recently selected node or to a reused local port.
func (a *autoOutbound) trackMember(conn any, tag string, onClose N.CloseHandlerFunc) N.CloseHandlerFunc {
	tracker, found := common.Cast[trafficcontrol.Tracker](conn)
	if !found {
		return onClose
	}
	meta := tracker.Metadata()
	id := meta.ID
	a.assigned.Store(id, tag)
	return N.AppendClose(onClose, func(error) {
		if _, ok := a.assigned.LoadAndDelete(id); ok {
			total, _ := a.used.LoadOrStore(tag, new(atomic.Int64))
			total.(*atomic.Int64).Add(meta.Upload.Load() + meta.Download.Load())
		}
	})
}

type connectionRow struct {
	ID            string   `json:"id"`
	Network       string   `json:"network"`
	Inbound       string   `json:"inbound"`
	InboundType   string   `json:"inboundType"`
	Source        string   `json:"source"`
	Destination   string   `json:"destination"`
	Original      string   `json:"original"`
	Host          string   `json:"host"`
	Protocol      string   `json:"protocol"`
	Rule          string   `json:"rule"`
	Process       string   `json:"process"`
	Chain         []string `json:"chain"`
	StartedAt     int64    `json:"startedAt"`
	Upload        int64    `json:"upload"`
	Download      int64    `json:"download"`
	UploadSpeed   int64    `json:"uploadSpeed"`
	DownloadSpeed int64    `json:"downloadSpeed"`
}

type connectionPage struct {
	Items         []connectionRow `json:"items"`
	Total         int             `json:"total"`
	Matched       int             `json:"matched"`
	UploadTotal   int64           `json:"uploadTotal"`
	DownloadTotal int64           `json:"downloadTotal"`
}

type connectionSample struct {
	at                                   time.Time
	upload, download, upSpeed, downSpeed int64
}

// The only state retained between samples is counters and a timestamp.
// The lowercased profile labels are local search keys, not response fields.
type connectionBook struct {
	manager  *trafficcontrol.Manager
	usage    *nodeCounters
	ingress  *chainIngress
	previous map[uuid.UUID]connectionSample
	labels   map[string]string
	before   string
	after    string
}

// For an extra-security group the traffic manager sees the exit as the
// terminal outbound. Snapshot the entry when the flow opens. Do not assign
// past bytes to whichever main selector happens to be active at poll time.
type chainIngress struct {
	mu      sync.Mutex
	entries map[uuid.UUID]string
	ring    [4096]uuid.UUID
	next    int
}

func (p *proxySet) rememberIngress(row *trafficcontrol.TrackerMetadata) {
	b := p.connections.ingress
	if b == nil || !p.isExit(row.Outbound) {
		return
	}
	main := p.selector.Selected(row.Metadata.Network)
	if main == nil {
		return
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	delete(b.entries, b.ring[b.next])
	b.entries[row.ID] = main.Tag()
	b.ring[b.next] = row.ID
	b.next = (b.next + 1) % len(b.ring)
}

func isChainOutbound(tag string) bool {
	return tag == chainBalanceTag || strings.HasPrefix(tag, chainMemberPrefix)
}

func (p *proxySet) isExit(tag string) bool {
	return isChainOutbound(tag) || (p.connections.after != "" && p.provider != nil && tag == p.provider.Tag())
}

func (p *proxySet) ingressTag(id uuid.UUID) string {
	if id == uuid.Nil && p.selector != nil {
		// The route preview has no flow ID. It reports the current selector.
		if current := p.selector.Selected("tcp"); current != nil {
			return current.Tag()
		}
	}
	if b := p.connections.ingress; b != nil {
		b.mu.Lock()
		defer b.mu.Unlock()
		return b.entries[id]
	}
	return ""
}

func (p *proxySet) flowIndex(row *trafficcontrol.TrackerMetadata) int {
	if p.isExit(row.Outbound) {
		return p.usageIndex(p.ingressTag(row.ID))
	}
	return p.usageIndex(row.Outbound)
}

// The traffic manager only retains the latest 1,000 closed connections.
// Listen while the UI sleeps and reconcile dropped events on status reads.
// Retain bounded IDs only, never the destinations or tracker metadata.
type nodeCounters struct {
	mu    sync.Mutex
	seen  map[uuid.UUID]bool
	ring  [2048]uuid.UUID
	next  int
	bytes []int64
}

func newNodeCounters(n int) *nodeCounters {
	return &nodeCounters{seen: make(map[uuid.UUID]bool), bytes: make([]int64, n)}
}

func (c *nodeCounters) add(row *trafficcontrol.TrackerMetadata, i int) {
	if i < 0 || i >= len(c.bytes) {
		return
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.seen[row.ID] {
		return
	}
	delete(c.seen, c.ring[c.next])
	c.ring[c.next] = row.ID
	c.next = (c.next + 1) % len(c.ring)
	c.seen[row.ID] = true
	c.bytes[i] += row.Upload.Load() + row.Download.Load()
}

func (c *nodeCounters) snapshot() []int64 {
	c.mu.Lock()
	defer c.mu.Unlock()
	return slices.Clone(c.bytes)
}

func (p *proxySet) usageIndex(tag string) int {
	if suffix, ok := strings.CutPrefix(tag, proxyPrefix); ok {
		if i, err := strconv.Atoi(suffix); err == nil && i >= 0 && i < len(p.out) {
			return i
		}
	}
	return -1
}

func (p *proxySet) observeUsage(manager *trafficcontrol.Manager) {
	if manager == nil {
		return
	}
	c := newNodeCounters(len(p.out))
	p.connections.manager = manager
	p.connections.usage = c
	events, done, err := manager.SubscribeEvents()
	if err != nil {
		return
	}
	// Closing the daemon's scope closes the manager observer and done.
	go func() {
		defer manager.UnSubscribeEvents(events)
		for {
			select {
			case <-done:
				return
			case event := <-events:
				if row := event.Metadata; row != nil {
					if event.Type == trafficcontrol.ConnectionEventClosed {
						c.add(row, p.flowIndex(row))
					} else if event.Type == trafficcontrol.ConnectionEventNew {
						p.rememberIngress(row)
					}
				}
			}
		}
	}()
}

// The embedded core runs without a public Clash API. Read only the local
// manager's numeric counters. An automatic group resolves after a tracker
// was created, so use the member recorded by that exact connection.
func (p *proxySet) nodeUsage() []int64 {
	b := &p.connections
	if b.manager == nil {
		return nil
	}
	for _, row := range b.manager.ClosedConnections() {
		b.usage.add(row, p.flowIndex(row))
	}
	totals := b.usage.snapshot()
	groups := make(map[string]*autoOutbound)
	if p.balance != nil {
		groups[balanceTag] = p.balance
	}
	for _, pool := range p.rulePools {
		if pool.live != nil {
			groups[pool.target] = pool.live
		}
	}
	for _, group := range groups {
		group.used.Range(func(tag, count any) bool {
			if i := p.usageIndex(tag.(string)); i >= 0 {
				totals[i] += count.(*atomic.Int64).Load()
			}
			return true
		})
	}
	for _, row := range b.manager.Connections() {
		tag := row.Outbound
		if p.isExit(tag) {
			tag = p.ingressTag(row.ID)
		}
		if group := groups[tag]; group != nil {
			if chosen, found := group.assigned.Load(row.ID); found {
				tag = chosen.(string)
			}
		}
		if i := p.usageIndex(tag); i >= 0 {
			totals[i] += row.Upload.Load() + row.Download.Load()
		}
	}
	return totals
}

func nodeRef(index int) string {
	return "node:" + strconv.Itoa(index)
}

func newConnectionBook(nodes []option.Outbound, options settings) connectionBook {
	b := connectionBook{labels: map[string]string{"proxy": "代理", "auto": "自动选择", "direct": "直连", "chain": "链式代理"}}
	hop := "chain"
	for i, out := range nodes {
		ref := nodeRef(i)
		b.labels[ref] = strings.ToLower(out.Tag)
		if options.ChainProfileID == options.MainProfileID && out.Tag == options.ChainNode {
			hop = ref
		}
	}
	if options.usesProvider() {
		hop = options.ChainConsent
	} else if hop == "chain" {
		b.labels[hop] += " " + strings.ToLower(options.ChainNode)
	}
	switch options.ChainStatus {
	case config.ChainStatusUnblocker:
		b.before = hop
	case config.ChainStatusExtraSecurity:
		b.after = hop
		if options.ChainGroup || options.fixedProvider() {
			b.ingress = &chainIngress{entries: make(map[uuid.UUID]string)}
		}
	}
	return b
}

// The router stores the actual group resolution in reverse. The profile's
// pinned detour lives inside its selected outbound, so expand that last hop
// separately in the same device-to-exit order as the chain settings page.
func (p *proxySet) flowChain(t *trafficcontrol.TrackerMetadata) []string {
	result := make([]string, 0, 4)
	appendNode := func(tag string) {
		suffix, ok := strings.CutPrefix(tag, proxyPrefix)
		index, err := strconv.Atoi(suffix)
		if !ok || err != nil || index < 0 || index >= len(p.out) {
			return
		}
		if p.connections.before != "" {
			result = append(result, p.connections.before)
		}
		result = append(result, nodeRef(index))
		if p.connections.after != "" {
			result = append(result, p.connections.after)
		}
	}
	for i := len(t.Chain) - 1; i >= 0; i-- {
		tag := t.Chain[i]
		switch tag {
		case selectedTag:
			result = append(result, "proxy")
		case directTag, fragmentTag:
			result = append(result, "direct")
		case balanceTag:
			result = append(result, "auto")
			if p.balance != nil {
				if chosen, found := p.balance.assigned.Load(t.ID); found {
					appendNode(chosen.(string))
				}
			}
		default:
			if p.isExit(tag) && p.connections.after != "" {
				main := p.ingressTag(t.ID)
				if strings.HasPrefix(main, proxyPrefix) {
					appendNode(main)
				} else {
					if main == balanceTag {
						result = append(result, "auto")
					}
					result = append(result, p.connections.after)
				}
			} else if strings.HasPrefix(tag, ruleTagPrefix) {
				result = append(result, "auto")
				for _, pool := range p.rulePools {
					if pool.live != nil && pool.target == tag {
						if chosen, found := pool.live.assigned.Load(t.ID); found {
							appendNode(chosen.(string))
						}
						break
					}
				}
			} else {
				appendNode(tag)
			}
		}
	}
	return result
}

// Sniffed fields are untrusted input. Never pass an HTTP request target,
// credentials, a raw host header, or a full process path into the UI.
func connectionHost(host string) string {
	if len(host) > 255 || strings.IndexFunc(host, func(r rune) bool {
		return r != '.' && r != '-' && r != '_' && !unicode.IsLetter(r) && !unicode.IsNumber(r)
	}) >= 0 {
		return ""
	}
	return host
}

func connectionAddr(addr M.Socksaddr) string {
	if addr.Addr.IsValid() {
		return net.JoinHostPort(addr.Addr.String(), strconv.Itoa(int(addr.Port)))
	}
	if host := connectionHost(addr.Fqdn); host != "" {
		return net.JoinHostPort(host, strconv.Itoa(int(addr.Port)))
	}
	return ""
}

func (p *proxySet) row(t *trafficcontrol.TrackerMetadata) connectionRow {
	m := &t.Metadata
	row := connectionRow{
		ID: t.ID.String(), StartedAt: t.CreatedAt.UnixMilli(),
		Network: m.Network, Inbound: m.Inbound, InboundType: m.InboundType,
		Source: connectionAddr(m.Source), Destination: connectionAddr(m.Destination),
		Host: connectionHost(cmp.Or(m.Domain, m.Destination.Fqdn)), Protocol: m.Protocol,
		Chain: p.flowChain(t), Upload: t.Upload.Load(), Download: t.Download.Load(),
	}
	if m.OriginDestination.Addr.IsValid() {
		row.Original = connectionAddr(m.OriginDestination)
	} else if m.RouteOriginalDestination.Addr.IsValid() {
		row.Original = connectionAddr(m.RouteOriginalDestination)
	}
	if info := m.ProcessInfo; info != nil && len(info.PackageNames) == 1 && !strings.HasPrefix(info.PackageNames[0], ownerPrefix) {
		row.Process = connectionHost(info.PackageNames[0])
	}
	if m.RouteRule != "" {
		// Use the match recorded at route time. Re-evaluating the current
		// rules would mislabel connections which survived a policy reload.
		rule := displayRule(m.RouteRule)
		if strings.Contains(rule, "://") || strings.ContainsAny(rule, "@?#") || strings.IndexFunc(rule, unicode.IsControl) >= 0 {
			rule = "rule"
		}
		if len(rule) > 512 {
			rule = strings.ToValidUTF8(rule[:512], "") + "…"
		}
		out := "proxy"
		if m.RouteOutbound == directTag || m.RouteOutbound == fragmentTag {
			out = "direct"
		}
		row.Rule = rule + " => route(" + out + ")"
	}
	return row
}

func (b *connectionBook) matches(row connectionRow, query string) bool {
	if query == "" {
		return true
	}
	for _, field := range []string{row.Host, row.Destination, row.Original, row.Source, row.Network, row.Protocol,
		row.Inbound, row.InboundType, row.Rule, row.Process, row.ID} {
		if strings.Contains(strings.ToLower(field), query) {
			return true
		}
	}
	for _, ref := range row.Chain {
		if strings.Contains(ref, query) || strings.Contains(b.labels[ref], query) {
			return true
		}
	}
	return false
}

// Paging and search requests may arrive between two visible timer ticks.
// Keep the previous rates in this case, instead of resetting every page.
func (p *proxySet) listConnections(manager *trafficcontrol.Manager, q request, now time.Time) *connectionPage {
	b := &p.connections
	trackers := manager.Connections()
	slices.SortFunc(trackers, func(a, b *trafficcontrol.TrackerMetadata) int {
		if c := b.CreatedAt.Compare(a.CreatedAt); c != 0 {
			return c
		}
		return slices.Compare(a.ID[:], b.ID[:])
	})
	current := make(map[uuid.UUID]connectionSample, len(trackers))
	page := &connectionPage{Items: make([]connectionRow, 0, min(q.Limit, len(trackers)))}
	page.UploadTotal, page.DownloadTotal = manager.Total()
	query := strings.ToLower(strings.TrimSpace(q.Query))
	remaining := 126 << 10 // leave space for the enclosing status and totals
	for _, t := range trackers {
		if t.OutboundType == C.TypeDNS {
			continue
		}
		page.Total++
		prior, seen := b.previous[t.ID]
		if elapsed := now.Sub(prior.at); !seen || elapsed >= 500*time.Millisecond {
			sample := connectionSample{at: now, upload: t.Upload.Load(), download: t.Download.Load()}
			if seen {
				sample.upSpeed = int64(float64(max(0, sample.upload-prior.upload)) / elapsed.Seconds())
				sample.downSpeed = int64(float64(max(0, sample.download-prior.download)) / elapsed.Seconds())
			}
			prior = sample
		}
		current[t.ID] = prior
		emit := page.Matched >= q.Offset && len(page.Items) < q.Limit && remaining > 0
		if query == "" && !emit {
			page.Matched++
			continue
		}
		row := p.row(t)
		if !q.Matches[row.ID] && !b.matches(row, query) {
			continue
		}
		page.Matched++
		if !emit {
			continue
		}
		row.UploadSpeed, row.DownloadSpeed = prior.upSpeed, prior.downSpeed
		data, err := json.Marshal(row)
		remaining -= len(data) + 1
		if err == nil && remaining >= 0 {
			page.Items = append(page.Items, row)
		}
	}
	b.previous = current
	return page
}

func connectionCommand(q request) status {
	if q.Offset < 0 || q.Limit < 0 || q.Limit > 100 || utf8.RuneCountInString(q.Query) > 256 {
		return emptyStatus(0).withCode(badRequest)
	}
	if q.Limit == 0 {
		q.Limit = 60
	}
	lifecycle.Lock()
	defer lifecycle.Unlock()
	if active == nil || active.proxies == nil || active.running == nil || active.running.Instance() == nil {
		return emptyStatus(0).withCode(notConnected)
	}
	manager := active.running.Instance().TrafficManager()
	if manager == nil {
		return emptyStatus(0).withCode(unsupportedMode)
	}
	response := emptyStatus(0)
	switch q.Op {
	case "connections":
		response.Connections = active.proxies.listConnections(manager, q, time.Now())
	case "closeConnection":
		if q.ID == "all" {
			manager.CloseAllConnections()
		} else {
			id, err := uuid.FromString(q.ID)
			if err != nil || id.String() != q.ID {
				return response.withCode(badRequest)
			}
			// A connection naturally closed after the previous snapshot is
			// already gone, which is a successful close in v6.2.1.
			if tracker := manager.Connection(id); tracker != nil {
				_ = tracker.Close()
			}
		}
	default:
		return response.withCode(badRequest)
	}
	return response
}
