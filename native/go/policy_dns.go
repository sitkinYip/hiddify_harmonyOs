package main

import (
	"context"
	"errors"
	"os"
	"path/filepath"

	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/dns"
	"github.com/sagernet/sing-box/dns/transport/fakeip"
	"github.com/sagernet/sing-box/experimental/cachefile"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/service"
)

var strategies = map[string]C.DomainStrategy{
	"": C.DomainStrategyAsIS, "auto": C.DomainStrategyAsIS,
	"prefer_ipv4": C.DomainStrategyPreferIPv4, "prefer_ipv6": C.DomainStrategyPreferIPv6,
	"ipv4_only": C.DomainStrategyIPv4Only, "ipv6_only": C.DomainStrategyIPv6Only,
}

func validStrategy(value string) bool {
	_, valid := strategies[value]
	return valid
}

// The proxy endpoint may be reachable only on the other address family.
// Prefer the direct DNS strategy without filtering endpoint addresses.
func (s settings) bootstrapStrategy() option.DomainStrategy {
	key := s.DirectDNSStrategy
	if key == "" || key == "auto" {
		key = s.IPv6Mode
	}
	switch key {
	case "ipv6_only", "prefer_ipv6":
		return option.DomainStrategy(C.DomainStrategyPreferIPv6)
	case "ipv4_only", "prefer_ipv4":
		return option.DomainStrategy(C.DomainStrategyPreferIPv4)
	}
	return option.DomainStrategy(C.DomainStrategyAsIS)
}

func (s settings) clientStrategy(server string) option.DomainStrategy {
	if !s.IPv6 {
		return option.DomainStrategy(C.DomainStrategyIPv4Only)
	}
	key := s.DNSStrategy
	if server == "domestic" {
		key = s.DirectDNSStrategy
	}
	if key == "" || key == "auto" {
		key = s.IPv6Mode
	}
	return option.DomainStrategy(strategies[key])
}

func (s settings) useFakeDNS() bool {
	return s.ServiceMode != "proxy" && s.FakeDNS && s.Final == "proxy"
}

// Existing domain decisions and the two diagnostic hosts precede FakeIP.
// sing-box does not allow a query_type selector with per-rule strategies.
// Follow v6.2.1's bypass_if_failed pattern for TXT, MX and other queries.
func (s settings) dnsPolicy(servers, decisions []fields) ([]fields, []fields) {
	for i, decision := range decisions {
		server, ok := decision["server"].(string)
		if !ok {
			continue // local NXDOMAIN
		}
		strategy := s.clientStrategy(server)
		if i == 0 && s.IPv6 {
			// The two fixed connectivity checks must test both families.
			strategy = option.DomainStrategy(C.DomainStrategyAsIS)
		}
		decision["strategy"] = strategy
	}
	remote := s.clientStrategy("remote")
	if s.useFakeDNS() {
		servers = append(servers, fields{"type": C.DNSTypeFakeIP, "tag": config.DNSFakeTag,
			"inet4_range": config.FakeIPRanges[0].String(), "inet6_range": config.FakeIPRanges[1].String()})
		// An explicit preference keeps sing-box in the per-rule strategy
		// mode that supports bypass_if_failed. Auto still allows both families.
		fakeStrategy := remote
		if fakeStrategy == option.DomainStrategy(C.DomainStrategyAsIS) {
			fakeStrategy = option.DomainStrategy(C.DomainStrategyPreferIPv4)
		}
		decisions = append(decisions, fields{"inbound": "vpn", "server": config.DNSFakeTag,
			"strategy": fakeStrategy, "rewrite_ttl": config.DEFAULT_DNS_TTL,
			"disable_cache": true, "bypass_if_failed": true})
	}
	return servers, append(decisions, fields{"server": "remote", "strategy": remote})
}

const fakeCacheName = "fakeip.db"

func (s settings) guardFakeRanges(dir string) bool {
	if s.useFakeDNS() {
		return true
	}
	// Apps can hold synthetic answers past a reconnect or a settings change.
	// Leave ordinary LAN routes alone on installations that never opted in.
	_, err := os.Lstat(filepath.Join(dir, fakeCacheName))
	return !errors.Is(err, os.ErrNotExist)
}

// The selector and provider device caches may change on each profile
// switch. All sessions must share one virtual-address namespace regardless
// of the selected provider. Isolate its cache in the DNS transport scope.
type persistentFakeDNS struct {
	adapter.FakeIPTransport
	cache *cachefile.CacheFile
	path  string
}

func registerFakeDNS(registry *dns.TransportRegistry, dir string) {
	dns.RegisterTransport(registry, C.DNSTypeFakeIP, func(ctx context.Context, logger log.ContextLogger,
		tag string, options option.FakeIPDNSServerOptions) (adapter.DNSTransport, error) {
		path := filepath.Join(dir, fakeCacheName)
		cache := cachefile.New(ctx, logger, option.CacheFileOptions{Enabled: true, Path: path, StoreFakeIP: true})
		child := service.ContextWith[adapter.CacheFile](service.ExtendContext(ctx), cache)
		transport, err := fakeip.NewTransport(child, logger, tag, options)
		if err != nil {
			return nil, err
		}
		store, ok := transport.(adapter.FakeIPTransport)
		if !ok {
			return nil, os.ErrInvalid
		}
		return &persistentFakeDNS{FakeIPTransport: store, cache: cache, path: path}, nil
	})
}

func (t *persistentFakeDNS) Start(stage adapter.StartStage, scope *adapter.Scope) error {
	if stage == adapter.StartStateInitialize {
		if info, err := os.Lstat(t.path); err == nil {
			if !info.Mode().IsRegular() {
				return os.ErrInvalid
			}
		} else if errors.Is(err, os.ErrNotExist) {
			file, err := os.OpenFile(t.path, os.O_CREATE|os.O_EXCL|os.O_RDWR, 0600)
			if err != nil {
				return err
			}
			if err = file.Close(); err != nil {
				return err
			}
		} else {
			return err
		}
	}
	// Register the cache before the transport so the store flushes first
	// during reverse-order teardown, including failed startup.
	if err := scope.Start("vpn-fakeip-cache", t.cache, stage); err != nil {
		return err
	}
	if stage == adapter.StartStateInitialize {
		if err := os.Chmod(t.path, 0600); err != nil {
			return err
		}
	}
	return t.FakeIPTransport.Start(stage, scope)
}
