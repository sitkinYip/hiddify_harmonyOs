package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http/httptest"
	"os"
	"slices"
	"strings"

	"github.com/hiddify/hiddify-core/v2/hcore"
)

// Exercise the actual v6.2.1 TestRoute against an isolated TUN and DoH.
// No test query ever reaches a public resolver or the requested website.
func testRouteProbe() error {
	for _, bad := range []request{
		{Target: ""}, {Target: "https://user:token@private.invalid"}, {Target: "host.invalid:0"},
		{Target: "example.invalid", Port: 65536}, {Target: "host.invalid:65536"}, {Target: "a..b"},
		{Target: "host.invalid", Network: "sctp"}, {Target: "host.invalid", Process: "not a package"},
		{Target: "bad\nhost.invalid"}, {Target: "[fe80::1%wlan0]"},
	} {
		if routeRequest(bad) != nil {
			return errors.New("route probe accepted invalid target")
		}
	}
	if routeCommand(request{Target: "127.0.0.1"}).Code != notConnected {
		return errors.New("route test allowed while disconnected")
	}
	if r := routeRequest(request{Target: "https://www.例子.测试:8443/path?token=private", Port: 9000}); r == nil || r.Target != "www.xn--fsqu00a.xn--0zwm56d" || r.Port != 8443 {
		return errors.New("route test IDNA or embedded URL port lost")
	}
	dir, err := os.MkdirTemp("", "hdy-route-test-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	f := &dnsFixture{}
	server := httptest.NewTLSServer(f)
	defer server.Close()
	proxy, err := localProxy(strings.TrimPrefix(server.URL, "https://"), 'R', 0)
	if err != nil {
		return err
	}
	defer proxy.Close()
	profile := fmt.Sprintf(`{"outbounds":[{"type":"http","tag":"private-node","server":"127.0.0.1","server_port":%d}]}`, proxy.Addr().(*net.TCPAddr).Port)
	config := fields{
		"dns": server.URL + "/remote", "directDns": server.URL + "/domestic", "splitDns": true,
		"testUrl": server.URL + "/generate_204", "bypassLan": true,
		"rules": []fields{
			{"enabled": true, "domains": []string{"blocked.invalid"}, "outbound": "block"},
			{"enabled": true, "domains": []string{"direct.invalid"}, "outbound": "direct"},
			{"enabled": true, "network": "udp", "ports": []string{"5683"}, "outbound": "block"},
		},
	}
	raw, _ := json.Marshal(config)
	s, code := openWithSettings(1, profile, "private-node", dir, string(raw))
	if code != ok {
		return fmt.Errorf("route test failed to start, code %d", code)
	}
	active = s
	defer func() {
		active = nil
		if s != nil {
			s.close()
		}
	}()
	ask := func(target, network string) *routeResult {
		raw, _ := json.Marshal(request{Op: "routeTest", Target: target, Network: network, Process: "com.test.private"})
		result := command(string(raw))
		value, _ := json.Marshal(result.Route)
		if result.Code != 0 || result.Route == nil || strings.Contains(string(value), "private-node") ||
			strings.Contains(string(value), "com.test.private") || strings.Contains(string(value), "=private") {
			return &routeResult{Rejection: "invalid result"}
		}
		return result.Route
	}
	if r := ask("[2001:db8::1]:9443", "tcp"); r.Destination != "[2001:db8::1]:9443" || !slices.Equal(r.Chain, []string{"proxy", "node:0"}) || r.Inbound != "vpn" || len(r.Servers) > 0 {
		return fmt.Errorf("unexpected IPv6 decision %+v", r)
	}
	if r := ask("http://127.0.0.1/path?token=private", ""); r.Destination != "127.0.0.1:80" || !slices.Equal(r.Chain, []string{"direct"}) || r.Rule == "" {
		return fmt.Errorf("unexpected LAN decision %+v", r)
	}
	if r := ask("192.0.2.1:53", "udp"); !r.Hijack || r.Rejection != "" || r.Rule == "" {
		return fmt.Errorf("missing hijack %+v", r)
	}
	if r := ask("192.0.2.1:5683", "udp"); r.Rejection != "reject" || r.Rule == "" {
		return fmt.Errorf("UDP did not get rejected %+v", r)
	}
	if r := ask("blocked.invalid", "tcp"); r.Rejection != "reject" || r.DNSFailure == "" || len(r.DNSRules) == 0 || len(r.Servers) != 0 || f.count.Load() != 0 {
		return fmt.Errorf("blocked DNS escaped %+v", r)
	}
	if r := ask("https://direct.invalid/path?secret=private", "tcp"); !slices.Contains(r.Addresses, "192.0.2.102") || !slices.Contains(r.Servers, "domestic (https)") || len(r.DNSRules) == 0 || !slices.Equal(r.Chain, []string{"direct"}) {
		return fmt.Errorf("direct rule mismatch %+v", r)
	}
	if r := ask("unmatched.invalid", "tcp"); !slices.Contains(r.Addresses, "192.0.2.101") || !slices.Contains(r.Servers, "remote (https)") || !slices.Equal(r.Chain, []string{"proxy", "node:0"}) {
		return fmt.Errorf("default rule mismatch %+v", r)
	}
	// A hypothetical request through a balancer cannot know which member
	// will be picked later. Keep the known detours and stop at the group.
	p := &proxySet{connections: connectionBook{before: "chain"}, out: s.proxies.out}
	group := &hcore.RouteTestResponse{RuleIndex: -1, Chain: []string{selectedTag, balanceTag}}
	if r := projectRoute(p, group); !slices.Equal(r.Chain, []string{"proxy", "chain", "auto"}) {
		return fmt.Errorf("hypothetical group acquired a real assignment %+v", r)
	}
	p.connections.before, p.connections.after = "", "chain"
	group.Chain[1] = nodeTag(0)
	if r := projectRoute(p, group); !slices.Equal(r.Chain, []string{"proxy", "node:0", "chain"}) {
		return fmt.Errorf("pinned exit was lost %+v", r)
	}
	active = nil
	if err := s.close(); err != nil {
		s = nil
		return err
	}
	config["fakeDns"] = true
	raw, _ = json.Marshal(config)
	s, code = openWithSettings(1, profile, "private-node", dir, string(raw))
	if code != ok {
		return fmt.Errorf("fake DNS probe startup %d", code)
	}
	active = s
	count := f.count.Load()
	if r := ask("synthetic.invalid", "tcp"); len(r.Addresses) == 0 || !strings.HasPrefix(r.Addresses[0], "198.18.") ||
		!slices.Equal(r.Chain, []string{"proxy", "node:0"}) || f.count.Load() != count {
		return fmt.Errorf("fake DNS decision mismatch %+v", r)
	}
	fmt.Fprintln(output, "Route probe: pinned TestRoute, dual DNS, Fake DNS, direct, rejection, DNS hijack, IPv6, UDP, package, outbound chain, URL redaction passed")
	return nil
}
