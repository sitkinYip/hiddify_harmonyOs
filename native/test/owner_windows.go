// Exercise the real sing-box owner searcher with the Windows in-memory TUN.
// Only Network Kit's answer is a fixture. No socket leaves this host.
package main

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"os"
	"slices"
	"strings"
	"sync/atomic"
	"time"

	"github.com/quic-go/quic-go"
	"github.com/sagernet/gvisor/pkg/tcpip"
	"github.com/sagernet/gvisor/pkg/tcpip/adapters/gonet"
	"github.com/sagernet/gvisor/pkg/tcpip/header"
	"github.com/sagernet/gvisor/pkg/tcpip/stack"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-tun"
	M "github.com/sagernet/sing/common/metadata"
)

func testOwnerRouting() error {
	if err := testOwnerPolicy(); err != nil {
		return err
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer listener.Close()
	const raw = `{"final":"direct","dnsFallback":true,"rules":[
		{"id":"domain","enabled":true,"outbound":"block","domains":["private.invalid"],"packageNames":["org.example.allowed"]},
		{"id":"deny","enabled":true,"outbound":"block","packageNames":["org.example.other"]},
		{"id":"allow","enabled":true,"outbound":"proxy","packageNames":["org.example.allowed"]},
		{"id":"blocked","enabled":true,"outbound":"block","ports":["446"]},
		{"id":"fragment","enabled":true,"outbound":"direct_with_fragment","ports":["445"]}
	]}`
	profile := fmt.Sprintf(`{"outbounds":[{"type":"socks","tag":"chosen","server":"127.0.0.1","server_port":%d}]}`,
		listener.Addr().(*net.TCPAddr).Port)
	if s, code := openWithSettings(1, profile, "chosen", os.TempDir(), raw); s != nil || code != badRequest {
		if s != nil {
			_ = s.close()
		}
		return fmt.Errorf("unregistered owner lookup was allowed (%d)", code)
	}
	var observed atomic.Uint32
	currentOwner.Store(&ownerBinding{find: func(protocol int32, source, target netip.AddrPort) string {
		if source.Port() == 54001 {
			return "org.example.other"
		}
		if source.Port() == 54002 {
			return ""
		}
		if source.Port() == 54003 {
			return ownerOther
		}
		if source.Port() == 54004 {
			return ownerSelf
		}
		if source.Port() == 54005 {
			if target == netip.MustParseAddrPort("192.0.2.7:8443") {
				if protocol == 6 {
					observed.Or(16)
				} else if protocol == 17 {
					observed.Or(32)
				}
			}
			return ownerStale
		}
		// transfer() binds distinct source ports for its real TCP flows.
		// A default proxy fallback alone would also complete the handshake.
		if protocol == 6 && target.Port() == 443 {
			if source.Port() == 49151 && source.Addr().Is4() {
				observed.Or(4)
			}
			if source.Port() == 49152 && source.Addr().Is6() {
				observed.Or(8)
			}
		}
		if protocol == 17 && target.Port() == 9999 {
			if target.Addr().Is4() {
				observed.Or(1)
			} else {
				observed.Or(2)
			}
			return "org.example.other"
		}
		return "org.example.allowed"
	}})
	defer currentOwner.Store(nil)
	s, code := openWithSettings(1, profile, "chosen", os.TempDir(), raw)
	if code != ok {
		return fmt.Errorf("owner fixture failed to initialize (%d)", code)
	}
	defer s.close()
	ctx := s.running.Instance().Context()
	router := s.running.Instance().Box().Router().(adapter.RouteProber)
	active = s
	defer func() { active = nil }()
	for _, name := range []string{"org.example.other", "org.example.allowed"} {
		result := routeCommand(request{Target: "192.0.2.2", Network: "tcp", Process: name})
		payload, err := json.Marshal(result)
		if err != nil || result.Code != ok || result.Route == nil ||
			(result.Route.Rejection != "") != (name == "org.example.other") ||
			strings.Contains(string(payload), name) || strings.Contains(string(payload), ownerPrefix) {
			return errors.New("owner preview or redaction failed")
		}
	}
	client, err := tun.NewGVisorStack(link.client)
	if err != nil {
		return err
	}
	defer client.Close()
	for _, pair := range [][2]string{{"172.19.0.1", "192.0.2.2"}, {"fdfe:dcba:9876::1", "2001:db8::2"}} {
		local, remote := netip.MustParseAddr(pair[0]), netip.MustParseAddr(pair[1])
		for source, expected := range map[uint16]string{54001: "", 54002: selectedTag, 54003: selectedTag} {
			probe := router.ProbeRoute(ctx, adapter.InboundContext{
				Inbound: "vpn", InboundType: "tun", Network: "tcp", Domain: "sky.rethinkdns.com",
				Source:      M.Socksaddr{Addr: local, Port: source},
				Destination: M.Socksaddr{Addr: remote, Port: 443},
			})
			if probe.Outbound != expected || (expected == "" && probe.Err == nil) {
				return fmt.Errorf("resolver safeguard failed for source %d, got %q", source, probe.Outbound)
			}
		}
		for _, domain := range tunnelProbeHosts {
			for source, expected := range map[uint16]string{54001: "", 54003: directTag, 54004: selectedTag} {
				probe := router.ProbeRoute(ctx, adapter.InboundContext{
					Inbound: "vpn", InboundType: "tun", Network: "tcp", Domain: domain,
					Source:      M.Socksaddr{Addr: local, Port: source},
					Destination: M.Socksaddr{Addr: remote, Port: 443},
				})
				if probe.Outbound != expected || (expected == "" && probe.Err == nil) {
					return fmt.Errorf("tunnel-probe exemption leaked for source %d, got %q", source, probe.Outbound)
				}
			}
		}
		for _, network := range []string{"tcp", "udp"} {
			for _, port := range []uint16{53, 443, 8443} {
				probe := router.ProbeRoute(ctx, adapter.InboundContext{
					Inbound: "vpn", InboundType: "tun", Network: network, Domain: tunnelProbeHosts[0],
					Source:      M.Socksaddr{Addr: local, Port: 54005},
					Destination: M.Socksaddr{Addr: remote, Port: port},
				})
				if probe.RuleIndex != 0 || probe.Outbound != "" || probe.Err == nil {
					return fmt.Errorf("expired owner failed to reject first for %s/%d", network, port)
				}
			}
			for _, test := range []struct {
				source, target uint16
				outbound       string
			}{
				{54000, 443, selectedTag}, {54001, 443, ""},
				{54002, 443, selectedTag}, {54003, 443, directTag},
				{54002, 445, selectedTag}, {54003, 445, fragmentTag},
				{54002, 446, ""}, {54003, 446, ""},
			} {
				probe := router.ProbeRoute(ctx, adapter.InboundContext{
					Inbound: "vpn", InboundType: "tun", Network: network,
					Source:      M.Socksaddr{Addr: local, Port: test.source},
					Destination: M.Socksaddr{Addr: remote, Port: test.target},
				})
				if probe.Outbound != test.outbound || (test.outbound == "" && probe.Err == nil) {
					return fmt.Errorf("owner %s %d => %d matched %q, want %q", network, test.source, test.target, probe.Outbound, test.outbound)
				}
			}
		}
		// transfer installs the source address on the in-memory client.
		if err := transfer(listener, client, local, remote); err != nil {
			return fmt.Errorf("owner-controlled TCP: %w", err)
		}
		network := header.IPv4ProtocolNumber
		if local.Is6() {
			network = header.IPv6ProtocolNumber
		}
		dst := tcpip.FullAddress{NIC: tun.DefaultNIC, Addr: tun.AddressFromAddr(remote), Port: 9999}
		conn, err := gonet.DialUDP(client, nil, &dst, network)
		if err != nil {
			return err
		}
		_, err = conn.Write([]byte{1})
		conn.Close()
		if err != nil {
			return err
		}
	}
	deadline := time.Now().Add(2 * time.Second)
	for observed.Load() != 15 && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if observed.Load() != 15 {
		return fmt.Errorf("owner finder missed a TCP or UDP first packet, coverage %04b", observed.Load())
	}
	if err := testOwnerSniff(listener.(*net.TCPListener), client); err != nil {
		return err
	}
	if observed.Load() != 63 {
		return errors.New("retired owner lookup did not run on the TUN")
	}
	if reloadPolicy(`{}`) != rebuildRequired ||
		reloadPolicy(strings.ReplaceAll(raw, "org.example.allowed", "org.example.new")) != rebuildRequired {
		return errors.New("owner snapshot changed without rebuild")
	}
	if reloadPolicy(strings.Replace(raw, `"ports":["446"]`, `"ports":["447"]`, 1)) != ok {
		return errors.New("hot reload failed with the same owner snapshot")
	}
	currentOwner.Store(nil)
	if reloadPolicy(raw) != rebuildRequired {
		return errors.New("retired owner lookup accepted a hot reload")
	}
	fmt.Fprintln(output, "Source bundle: dual-stack TUN TCP/UDP lookups, package matching and unknown fallback passed")
	return nil
}

// Real ClientHello traffic on a nonstandard port. Without SNI sniffing both
// hosts would be proxied. The disposable SOCKS listener never forwards data.
func testOwnerSniff(listener *net.TCPListener, client *stack.Stack) error {
	defer listener.SetDeadline(time.Time{})
	remote := netip.MustParseAddrPort("192.0.2.7:8443")
	target := tcpip.FullAddress{NIC: tun.DefaultNIC, Addr: tun.AddressFromAddr(remote.Addr()), Port: remote.Port()}
	local := tcpip.FullAddress{NIC: tun.DefaultNIC, Addr: tun.AddressFromAddr(netip.MustParseAddr("172.19.0.1"))}
	for _, protocol := range []string{"tls", "quic"} {
		for _, test := range []struct {
			port    uint16
			domain  string
			allowed bool
		}{{51101, "allowed.invalid", true}, {51102, "private.invalid", false}, {54005, "allowed.invalid", false}} {
			local.Port = test.port
			ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
			config := &tls.Config{ServerName: test.domain, NextProtos: []string{"h3"}}
			done := make(chan error, 1)
			go func(bind tcpip.FullAddress) {
				if protocol == "quic" {
					conn, err := gonet.DialUDP(client, &bind, nil, header.IPv4ProtocolNumber)
					if err == nil {
						_, _ = quic.Dial(ctx, conn, net.UDPAddrFromAddrPort(remote), config, nil)
						conn.Close()
					}
					done <- err
					return
				}
				conn, err := gonet.DialTCPWithBind(ctx, client, bind, target, header.IPv4ProtocolNumber)
				if err == nil {
					_ = tls.Client(conn, config).HandshakeContext(ctx)
					conn.Close()
				}
				done <- err
			}(local)
			listener.SetDeadline(time.Now().Add(time.Second))
			proxyConn, err := listener.Accept()
			if proxyConn != nil {
				proxyConn.Close()
			}
			cancel()
			// A stale identity may be reset on SYN, before sending a ClientHello.
			if dialErr := <-done; dialErr != nil && test.port != 54005 {
				return fmt.Errorf("owner %s setup: %w", protocol, dialErr)
			}
			if (test.allowed && err != nil) || (!test.allowed && !errors.Is(err, os.ErrDeadlineExceeded)) {
				return fmt.Errorf("owner %s failed SNI decision for %s from %d", protocol, test.domain, test.port)
			}
		}
	}
	fmt.Fprintln(output, "Source domains: TLS and QUIC on 8443, allowed, blocked and expired controls passed")
	return nil
}

func testOwnerPolicy() error {
	src := []string{"org.example.client"}
	for _, invalid := range []routeRule{
		{Outbound: "direct", PackageNames: src},
		{Outbound: "direct_with_fragment", PackageNames: src},
		{Outbound: "block", Protocols: []string{"dns"}, PackageNames: src},
		{Outbound: "block", PackageNames: []string{"org.example.invalid "}},
		{Outbound: "block", PackageNames: []string{ownerOther}},
		{Outbound: "proxy", PackageNames: []string{ownerSelf}},
		{Outbound: "proxy", PackageNames: []string{ownerStale}},
		{Outbound: "proxy", PackageNames: []string{src[0], src[0]}},
	} {
		if _, ok := invalid.compile(); ok {
			return errors.New("unsafe owner condition accepted")
		}
	}
	for _, option := range []string{`"serviceMode":"proxy"`, `"serverless":true`} {
		if _, valid := readSettings(`{` + option + `,"rules":[{"enabled":true,"outbound":"proxy","packageNames":["org.example.client"]}]}`); valid {
			return errors.New("owner condition accepted outside VPN proxy mode")
		}
	}
	rule := routeRule{Enabled: true, Outbound: "block", Domains: []string{"private.invalid"}, PackageNames: src}
	var policy routingPolicy
	if !policy.addRule(context.Background(), settings{}, rule, "", "domestic") ||
		len(policy.routes) != 1 || len(policy.dns) != 0 || policy.routes[0]["inbound"] != "vpn" {
		return errors.New("application condition leaked into DNS or lost its inbound")
	}
	encoded, err := json.Marshal(policy.routes)
	if err != nil || strings.Contains(string(encoded), src[0]) || !strings.Contains(string(encoded), ownerToken(src[0])) {
		return errors.New("route options exposed an application name")
	}
	sniffs := policy.sniffRules()
	if len(sniffs) < 2 || sniffs[0]["inbound"] != "vpn" || sniffs[0]["port"] != nil ||
		!slices.Equal(sniffs[0]["package_name"].([]string), []string{ownerToken(src[0])}) ||
		!slices.Equal(sniffs[0]["network"].([]string), []string{"tcp", "udp"}) ||
		!slices.Equal(sniffs[0]["sniffer"].([]string), []string{"tls", "http", "quic"}) {
		return errors.New("owner-only domain policies missed nonstandard TLS or QUIC ports")
	}
	rule.Outbound, rule.ProxyFilter = "proxy", "fixture"
	if policy.addRule(context.Background(), settings{}, rule, "", "") {
		return errors.New("missing named proxy group fell back to the default")
	}
	groups := settings{pools: map[string]*rulePool{"fixture": {target: "chosen"}}}
	if !policy.addRule(context.Background(), groups, rule, "", "") ||
		policy.routes[1]["outbound"] != "chosen" || len(policy.dns) != 0 {
		return errors.New("owner policy failed to use the requested proxy group")
	}
	return nil
}
