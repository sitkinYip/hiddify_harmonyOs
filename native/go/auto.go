package main

import (
	"context"
	"errors"
	"net"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/adapter/outbound"
	"github.com/sagernet/sing-box/common/monitoring"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/protocol/group/balancer"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	"github.com/sagernet/sing/service"
)

const balanceTag = "hdy-balance"

func (s *settings) normalizeAuto() bool {
	switch s.AutoMode {
	case config.DefaultProxyLowest, config.DefaultProxyFirst, config.DefaultProxyStable, config.DefaultProxySpread,
		config.DefaultProxyGaming, config.DefaultProxyStreaming, config.DefaultProxyFirstAlive, config.DefaultProxySpeed:
	case config.DefaultProxyBalance:
		s.AutoMode = config.DefaultProxySpread
	default:
		return false
	}
	// Accept the same aliases as v2/config/auto_mode.go. Keep profile data
	// out of these settings: the user picks the strategy in the app.
	switch s.BalancerStrategy {
	case "", balancer.StrategyPool, balancer.StrategyRoundRobin, balancer.StrategyStickySessions,
		balancer.StrategyConsistentHashing, balancer.StrategyLowestDelay, config.DefaultProxyFirstAlive:
	case "roundRobin":
		s.BalancerStrategy = balancer.StrategyRoundRobin
	case "consistentHashing":
		s.BalancerStrategy = balancer.StrategyConsistentHashing
	case "stickySessions":
		s.BalancerStrategy = balancer.StrategyStickySessions
	case "lowestDelay", "leastPing":
		s.BalancerStrategy = balancer.StrategyLowestDelay
	case "firstAlive":
		s.BalancerStrategy = config.DefaultProxyFirstAlive
	default:
		return false
	}
	if s.AutoMode != config.DefaultProxySpread {
		s.BalancerStrategy = ""
	}
	return true
}

func (s settings) preferFirst() bool {
	return s.AutoMode == config.DefaultProxyFirst || s.AutoMode == config.DefaultProxyFirstAlive ||
		s.BalancerStrategy == config.DefaultProxyFirstAlive
}

func (s settings) usesBalancer() bool {
	return s.AutoMode != config.DefaultProxyLowest && s.AutoMode != config.DefaultProxyFirst && s.AutoMode != config.DefaultProxySpeed
}

func (s settings) jitterWeight() int {
	switch s.AutoMode {
	case config.DefaultProxyGaming:
		return 2
	case config.DefaultProxyStreaming:
		return 1
	}
	return 0
}

func firstTag(tags []string, tag string) {
	if i := slices.Index(tags, tag); i > 0 {
		copy(tags[1:i+1], tags[:i])
		tags[0] = tag
	}
}

// The fork's balancer.scored is private. Convert our bounded, cancellable
// batch to the history its strategies consume. A transfer failure matters
// only if another member proved the endpoint works (balancer/h_score.go).
func (s settings) scoreHistory(delays, jitters []int, samples map[int]transferSample) map[string]*adapter.URLTestHistory {
	now := time.Now()
	history := make(map[string]*adapter.URLTestHistory, len(delays))
	weight, worst, passed := s.jitterWeight(), 0, false
	for i, delay := range delays {
		h := &adapter.URLTestHistory{Time: now, Delay: monitoring.TimeoutDelay}
		history[nodeTag(i)] = h
		if delay <= 0 {
			continue
		}
		if i < len(jitters) {
			h.Jitter = uint16(max(0, jitters[i]))
		}
		h.Delay = uint16(min(delay+weight*int(h.Jitter), int(monitoring.TimeoutDelay)-1))
		if ms := samples[i].ms; ms != 0 {
			success := ms > 0
			h.Transfer = &success
			passed = passed || success
			if !success {
				continue
			}
		}
		worst = max(worst, int(h.Delay))
	}
	if passed {
		for _, h := range history {
			if h.Transfer != nil && !*h.Transfer {
				h.Delay = uint16(min(int(h.Delay)+worst, int(monitoring.TimeoutDelay)-1))
			}
		}
	}
	return history
}

// The fork's Balancer subscribes to its private monitoring service. Here the
// controller owns probing, including network handoffs, cancellation, manual
// checks and the transfer budget. Feed that one stream of results directly
// to the same upstream strategies. Register on this service's registry only.
type autoOutbound struct {
	outbound.Adapter
	connection adapter.ConnectionManager
	options    option.BalancerOutboundOptions
	choice     atomic.Value // one concrete strategy type for the lifetime of this group
	regionTags []string     // updated only while the controller mutex is held
	recentMu   sync.Mutex   // order concurrent TUN assignments and resets, never held across a dial
	lastMember int          // original node index + 1, zero until a flow is assigned
	assigned   sync.Map     // live traffic manager UUID -> selected member tag
	used       sync.Map     // member tag -> completed routed bytes (*atomic.Int64)
}

func registerAuto(ctx context.Context) bool {
	registry, valid := service.FromContext[adapter.OutboundRegistry](ctx).(*outbound.Registry)
	if !valid {
		return false
	}
	outbound.Register(registry, C.TypeBalancer, func(ctx context.Context, router adapter.Router, logger log.ContextLogger, tag string, opts option.BalancerOutboundOptions) (adapter.Outbound, error) {
		if tag != balanceTag && tag != chainBalanceTag && !strings.HasPrefix(tag, ruleTagPrefix) {
			return balancer.NewLoadBalance(ctx, router, logger, tag, opts)
		}
		connections := service.FromContext[adapter.ConnectionManager](ctx)
		if connections == nil || len(opts.Outbounds) < 2 {
			return nil, errors.New("invalid automatic group")
		}
		return &autoOutbound{
			Adapter:    outbound.NewAdapter(C.TypeBalancer, tag, []string{N.NetworkTCP, N.NetworkUDP}, opts.Outbounds),
			connection: connections,
			options:    opts,
		}, nil
	})
	return true
}

func (a *autoOutbound) distributed() bool {
	return a.options.Strategy != balancer.StrategyLowestDelay && a.options.Pool != 1
}

// Construct only after the first scan: Lazy.Network reports TCP+UDP for
// every protocol until the first dial. Only complete chains appear in out.
func (a *autoOutbound) strategy(out []adapter.Outbound, history map[string]*adapter.URLTestHistory, tags []string) (balancer.Strategy, error) {
	members := make(map[string]adapter.Outbound, len(out))
	for _, member := range out {
		if member != nil {
			members[member.Tag()] = member
		}
	}
	ordered := make([]adapter.Outbound, 0, len(tags))
	for _, tag := range tags {
		member := members[tag]
		if member == nil {
			return nil, errors.New("incomplete automatic group")
		}
		ordered = append(ordered, member)
	}
	switch a.options.Strategy {
	case balancer.StrategyPool:
		return balancer.NewPool(ordered, a.options)
	case balancer.StrategyRoundRobin:
		return balancer.NewRoundRobin(ordered, a.options), nil
	case balancer.StrategyStickySessions:
		return balancer.NewStickySession(ordered, a.options)
	case balancer.StrategyConsistentHashing:
		return balancer.NewConsistentHashing(ordered, a.options), nil
	case balancer.StrategyLowestDelay:
		// A fresh LowestDelay treats its first member as already selected.
		// Seed it with the best measured path before applying stay/tolerance.
		slices.SortStableFunc(ordered, func(x, y adapter.Outbound) int {
			return int(history[x.Tag()].Delay) - int(history[y.Tag()].Delay)
		})
		return balancer.NewLowestDelay(ordered, a.options), nil
	}
	return nil, errors.New("unknown automatic strategy")
}

func (a *autoOutbound) update(out []adapter.Outbound, history map[string]*adapter.URLTestHistory) (int, error) {
	return a.updateRegional(out, history, false)
}

func (a *autoOutbound) updateRegional(out []adapter.Outbound, history map[string]*adapter.URLTestHistory, regional bool) (int, error) {
	strategy, _ := a.choice.Load().(balancer.Strategy)
	tags := a.options.Outbounds
	if regional {
		// A strategy may fall back to an untested member when no healthy
		// member supports UDP. Keep excluded transports out of its ring.
		tags = make([]string, 0, len(a.options.Outbounds))
		for _, tag := range a.options.Outbounds {
			if h := history[tag]; h != nil && h.Delay > 0 && h.Delay < monitoring.TimeoutDelay {
				tags = append(tags, tag)
			}
		}
		if len(tags) == 0 {
			return -1, nil
		}
		if !slices.Equal(tags, a.regionTags) {
			strategy = nil
		}
	}
	if strategy == nil {
		var err error
		strategy, err = a.strategy(out, history, tags)
		if err != nil {
			return -1, err
		}
		if regional {
			a.regionTags = tags
			a.forgetRecent(-1)
		}
	}
	strategy.UpdateOutboundsInfo(history)
	a.choice.Store(strategy)
	tag := strategy.Now()
	// Hashing strategies have no single "now". Keep a healthy reference
	// internally for scan scheduling and never report it as the user's node.
	first := -1
	for i, member := range out {
		if member == nil || history[member.Tag()].Delay >= monitoring.TimeoutDelay {
			continue
		}
		if member.Tag() == tag {
			return i, nil
		}
		if first < 0 {
			first = i
		}
	}
	return first, nil
}

func (a *autoOutbound) recent() int {
	a.recentMu.Lock()
	defer a.recentMu.Unlock()
	return a.lastMember - 1
}

func (a *autoOutbound) forgetRecent(index int) {
	a.recentMu.Lock()
	defer a.recentMu.Unlock()
	if index < 0 || a.lastMember == index+1 {
		a.lastMember = 0
	}
}

// Internal DoH, health and transfer checks never enter the TUN connection
// handlers. Exclude the app's tunnel diagnostics too when SNI/DNS identifies
// their host. Do not keep any of the flow's source or destination metadata.
func userFlow(metadata *adapter.InboundContext) bool {
	client := metadata.Inbound == "vpn" || strings.HasPrefix(metadata.Inbound, config.InboundMixedTag) ||
		strings.HasPrefix(metadata.Inbound, config.InboundLanSharingTag)
	if !client || metadata.Destination.Port == 53 || metadata.Protocol == C.ProtocolDNS {
		return false
	}
	if metadata.Destination.Port == 443 {
		for _, host := range tunnelProbeHosts {
			if strings.EqualFold(strings.TrimSuffix(metadata.Domain, "."), host) ||
				strings.EqualFold(strings.TrimSuffix(metadata.Destination.Fqdn, "."), host) {
				return false
			}
		}
	}
	return true
}

func (a *autoOutbound) pick(metadata *adapter.InboundContext, network string, destination M.Socksaddr, fromTUN bool) (adapter.Outbound, error) {
	strategy, _ := a.choice.Load().(balancer.Strategy)
	if strategy == nil {
		return nil, errors.New("automatic group not ready")
	}
	if metadata == nil {
		metadata = &adapter.InboundContext{Destination: destination, Network: network}
	}
	track := fromTUN && a.distributed() && userFlow(metadata)
	if track {
		a.recentMu.Lock()
		defer a.recentMu.Unlock()
	}
	out := strategy.Select(*metadata, network, true)
	if out == nil || !slices.Contains(out.Network(), network) {
		return nil, errors.New("no member for network")
	}
	metadata.SetRealOutbound(out.Tag())
	if track {
		// The strategy's slot number differs from the original profile index
		// for sorted members and chains that exclude their own fixed hop.
		if suffix, ok := strings.CutPrefix(out.Tag(), proxyPrefix); ok {
			if i, err := strconv.Atoi(suffix); err == nil && i >= 0 && i < maxNodes {
				a.lastMember = i + 1
			}
		}
	}
	return out, nil
}

func (a *autoOutbound) DialContext(ctx context.Context, network string, destination M.Socksaddr) (net.Conn, error) {
	out, err := a.pick(adapter.ContextFrom(ctx), network, destination, false)
	if err != nil {
		return nil, err
	}
	return out.DialContext(ctx, network, destination)
}

func (a *autoOutbound) ListenPacket(ctx context.Context, destination M.Socksaddr) (net.PacketConn, error) {
	out, err := a.pick(adapter.ContextFrom(ctx), N.NetworkUDP, destination, false)
	if err != nil {
		return nil, err
	}
	return out.ListenPacket(ctx, destination)
}

// Resolve before connection setup, just as upstream Balancer does. This
// associates dial/answer observations with the actual member, and keeps
// IPv6 fallback attempts of a connection on the same selected route.
func (a *autoOutbound) NewConnection(ctx context.Context, conn net.Conn, metadata adapter.InboundContext, onClose N.CloseHandlerFunc) {
	out, err := a.pick(&metadata, N.NetworkTCP, metadata.Destination, true)
	if err != nil {
		N.CloseOnHandshakeFailure(conn, onClose, err)
		return
	}
	onClose = a.trackMember(conn, out.Tag(), onClose)
	if handler, ok := out.(adapter.ConnectionHandler); ok {
		handler.NewConnection(ctx, conn, metadata, onClose)
	} else {
		a.connection.NewConnection(ctx, out, conn, metadata, onClose)
	}
}

func (a *autoOutbound) NewPacketConnection(ctx context.Context, conn N.PacketConn, metadata adapter.InboundContext, onClose N.CloseHandlerFunc) {
	out, err := a.pick(&metadata, N.NetworkUDP, metadata.Destination, true)
	if err != nil {
		N.CloseOnHandshakeFailure(conn, onClose, err)
		return
	}
	onClose = a.trackMember(conn, out.Tag(), onClose)
	if handler, ok := out.(adapter.PacketConnectionHandler); ok {
		handler.NewPacketConnection(ctx, conn, metadata, onClose)
	} else {
		a.connection.NewPacketConnection(ctx, out, conn, metadata, onClose)
	}
}
