package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"time"

	"github.com/hiddify/hiddify-core/v2/config"
	mdns "github.com/miekg/dns"
	"github.com/sagernet/gvisor/pkg/tcpip"
	"github.com/sagernet/gvisor/pkg/tcpip/adapters/gonet"
	"github.com/sagernet/gvisor/pkg/tcpip/header"
	"github.com/sagernet/gvisor/pkg/tcpip/stack"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/dns"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-tun"
)

const testCN = "12345678-1234-1234-1234-1234567890ab"
const testAds = "32145678-1234-1234-1234-1234567890cd"

func testRevisions(dir string) error {
	for _, rev := range []string{"/storage/file", "../", "C:\\rules", strings.ToUpper(testCN), testCN + "/x", "1234", testCN + "\n"} {
		for _, key := range []string{"cnRevision", "adsRevision"} {
			raw, _ := json.Marshal(fields{key: rev})
			if _, valid := readSettings(string(raw)); valid {
				return fmt.Errorf("unsafe %s revision accepted", key)
			}
		}
	}
	for _, raw := range []string{`{"dnsStrategy":"invalid"}`, `{"directDnsStrategy":"ipv6"}`, `{"fakeDns":"false"}`} {
		if _, valid := readSettings(raw); valid {
			return errors.New("invalid DNS settings accepted")
		}
	}
	dest := filepath.Join(dir, "rules")
	if err := os.MkdirAll(dest, 0700); err != nil {
		return err
	}
	for _, name := range append(append([]string{}, bundledRules["cn"]...), bundledRules["ads"]...) {
		data, err := os.ReadFile(filepath.Join(os.Getenv("HIDDIFY_TEST_RULES"), name))
		if err != nil {
			return err
		}
		rev := testCN
		if !strings.Contains(name, "-cn") {
			rev = testAds
		}
		if err = os.WriteFile(filepath.Join(dest, "builtin-"+rev+"-"+name), data, 0600); err != nil {
			return err
		}
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	s := settings{CNDirect: true, BlockAds: true, CNRevision: testCN, AdsRevision: testCN}
	if new(routingPolicy).compile(ctx, s, dir, "domestic") {
		return errors.New("missing ad revision ignored")
	}
	s.AdsRevision = testAds
	if !new(routingPolicy).compile(ctx, s, dir, "domestic") {
		return errors.New("valid builtin revisions rejected")
	}
	return nil
}

type dnsFixture struct {
	dir, profile, url string
	count             atomic.Int32
}

func (f *dnsFixture) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path == "/generate_204" {
		w.WriteHeader(204)
		return
	}
	body, err := io.ReadAll(r.Body)
	var q mdns.Msg
	if err != nil || q.Unpack(body) != nil || len(q.Question) != 1 {
		w.WriteHeader(400)
		return
	}
	f.count.Add(1)
	v4, v6 := "192.0.2.101", "2001:db8::101"
	if r.URL.Path == "/domestic" {
		v4, v6 = "192.0.2.102", "2001:db8::102"
	} else if r.URL.Path != "/remote" {
		w.WriteHeader(404)
		return
	}
	question := q.Question[0]
	var reply *mdns.Msg
	if question.Qtype == mdns.TypeTXT {
		// This version of sing-box's FixedResponseTXT labels records as A.
		reply = new(mdns.Msg).SetReply(&q)
		reply.Answer = []mdns.RR{&mdns.TXT{Hdr: mdns.RR_Header{Name: question.Name, Rrtype: mdns.TypeTXT, Class: mdns.ClassINET, Ttl: 60}, Txt: []string{"via-https"}}}
	} else {
		address := v4
		if question.Qtype == mdns.TypeAAAA {
			address = v6
		}
		reply = dns.FixedResponse(q.Id, question, []netip.Addr{netip.MustParseAddr(address)}, 60)
	}
	raw, _ := reply.Pack()
	w.Header().Set("Content-Type", "application/dns-message")
	_, _ = w.Write(raw)
}

func (f *dnsFixture) start(fake, ipv6 bool, remote, direct string) (*session, error) {
	raw, _ := json.Marshal(fields{
		"dns": f.url + "/remote", "directDns": f.url + "/domestic", "splitDns": true, "ipv6": ipv6,
		"testUrl": f.url + "/generate_204", "cnDirect": true, "blockAds": true, "bypassLan": true,
		"cnRevision": testCN, "adsRevision": testAds, "fakeDns": fake,
		"dnsStrategy": remote, "directDnsStrategy": direct,
		"rules": []fields{
			{"enabled": true, "domains": []string{"blocked.invalid"}, "outbound": "block"},
			{"enabled": true, "domains": []string{"direct.invalid"}, "outbound": "direct"},
		},
	})
	s, code := openWithSettings(1, f.profile, "local", f.dir, string(raw))
	if code != ok {
		return nil, fmt.Errorf("DNS startup fake=%v strategies %s/%s code %d", fake, remote, direct, code)
	}
	return s, nil
}

func (f *dnsFixture) checkStrategies(ipv6 bool, remote, direct string, wantRemote, wantDirect []string) error {
	s, err := f.start(false, ipv6, remote, direct)
	if err != nil {
		return err
	}
	defer s.close()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	for name, want := range map[string][]string{"unmatched.invalid": wantRemote, "www.qq.com": wantDirect, "direct.invalid": wantDirect} {
		// A preferred answer may cancel a slower sibling lookup. Check
		// both query families separately before checking lookup order.
		for _, kind := range []uint16{mdns.TypeA, mdns.TypeAAAA} {
			q := new(mdns.Msg).SetQuestion(name+".", kind)
			r, err := s.proxies.dns.Exchange(ctx, q, adapter.DNSQueryOptions{})
			wantCount := 0
			for _, ip := range want {
				if netip.MustParseAddr(ip).Is4() == (kind == mdns.TypeA) {
					wantCount = 1
				}
			}
			if err != nil || r == nil || len(r.Answer) != wantCount {
				return fmt.Errorf("family filter %s type %d, expected %d, got %v: %v", name, kind, wantCount, r, err)
			}
		}
		answers, err := s.proxies.dns.Lookup(ctx, name, adapter.DNSQueryOptions{})
		if err != nil || len(answers) == 0 || len(answers) > len(want) {
			return fmt.Errorf("lookup %s under %s/%s got %v want %v: %v", name, remote, direct, answers, want, err)
		}
		for i, addr := range answers {
			if addr.String() != want[i] {
				return fmt.Errorf("lookup order %s got %v want %v", name, answers, want)
			}
		}
	}
	return nil
}

func fakeStack() (*stack.Stack, error) {
	client, err := tun.NewGVisorStack(link.client)
	if err != nil {
		return nil, err
	}
	for _, ip := range []string{"172.19.0.1", "fdfe:dcba:9876::1"} {
		addr := netip.MustParseAddr(ip)
		protocol := header.IPv4ProtocolNumber
		if addr.Is6() {
			protocol = header.IPv6ProtocolNumber
		}
		if e := client.AddProtocolAddress(tun.DefaultNIC, tcpip.ProtocolAddress{Protocol: protocol, AddressWithPrefix: tun.AddressFromAddr(addr).WithPrefix()}, stack.AddressProperties{}); e != nil {
			client.Close()
			return nil, errors.New(e.String())
		}
	}
	return client, nil
}

func fakeQuery(client *stack.Stack, name string, kind uint16) (string, error) {
	target := tcpip.FullAddress{NIC: tun.DefaultNIC, Addr: tun.AddressFromAddr(netip.MustParseAddr("172.19.0.2")), Port: 53}
	conn, err := gonet.DialUDP(client, nil, &target, header.IPv4ProtocolNumber)
	if err != nil {
		return "", err
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(3 * time.Second))
	msg := new(mdns.Msg).SetQuestion(name+".", kind)
	packed, _ := msg.Pack()
	if _, err = conn.Write(packed); err != nil {
		return "", err
	}
	var data [2048]byte
	n, err := conn.Read(data[:])
	if err != nil {
		return "", err
	}
	var r mdns.Msg
	if err = r.Unpack(data[:n]); err != nil || msg.Id != r.Id {
		return "", errors.New("invalid DNS response")
	}
	if r.Rcode == mdns.RcodeNameError {
		return "NXDOMAIN", nil
	}
	if r.Rcode != mdns.RcodeSuccess {
		return "", fmt.Errorf("DNS rcode %d", r.Rcode)
	}
	if len(r.Answer) == 0 {
		return "", nil
	}
	switch v := r.Answer[0].(type) {
	case *mdns.A:
		return v.A.String(), nil
	case *mdns.AAAA:
		return v.AAAA.String(), nil
	case *mdns.TXT:
		return v.Txt[0], nil
	}
	return "", errors.New("unexpected DNS record")
}

// The loopback HTTP proxy answers only CONNECT fake-flow.invalid:8080.
// Sending the synthetic address as the proxy destination must fail here.
func checkMappedFlow(client *stack.Stack, addr netip.Addr) error {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	target := tcpip.FullAddress{NIC: tun.DefaultNIC, Addr: tun.AddressFromAddr(addr), Port: 8080}
	protocol := header.IPv4ProtocolNumber
	if addr.Is6() {
		protocol = header.IPv6ProtocolNumber
	}
	c, err := gonet.DialContextTCP(ctx, client, target, protocol)
	if err != nil {
		return err
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(3 * time.Second))
	if _, err = c.Write([]byte("x")); err != nil {
		return err
	}
	var b [1]byte
	if _, err = io.ReadFull(c, b[:]); err != nil || b[0] != 'F' {
		return fmt.Errorf("virtual destination not restored for %v: %v", addr, err)
	}
	return nil
}

func (f *dnsFixture) checkFake(previous []netip.Addr) ([]netip.Addr, error) {
	s, err := f.start(true, true, "auto", "ipv4_only")
	if err != nil {
		return nil, err
	}
	defer s.close()
	client, err := fakeStack()
	if err != nil {
		return nil, err
	}
	defer client.Close()
	before := f.count.Load()
	for _, ip := range previous {
		if err = checkMappedFlow(client, ip); err != nil {
			return nil, err
		}
	}
	var current []netip.Addr
	for i, kind := range []uint16{mdns.TypeA, mdns.TypeAAAA} {
		result, err := fakeQuery(client, "fake-flow.invalid", kind)
		ip, parseErr := netip.ParseAddr(result)
		if err != nil || parseErr != nil || !config.FakeIPRanges[i].Contains(ip) || len(previous) > 0 && previous[i] != ip {
			return nil, fmt.Errorf("unexpected virtual DNS reply %s: %v", result, err)
		}
		if err = checkMappedFlow(client, ip); err != nil {
			return nil, err
		}
		current = append(current, ip)
	}
	s.nodes.mu.Lock()
	s.nodes.networkLocked(1)
	s.nodes.mu.Unlock()
	for _, ip := range current {
		if err = checkMappedFlow(client, ip); err != nil {
			return nil, err
		}
	}
	for _, tc := range []struct {
		host string
		kind uint16
		want string
	}{
		{"blocked.invalid", mdns.TypeA, "NXDOMAIN"}, {"ad.weixin.qq.com", mdns.TypeAAAA, "NXDOMAIN"},
		{"www.qq.com", mdns.TypeAAAA, ""},
		{"direct.invalid", mdns.TypeA, "192.0.2.102"}, {"www.qq.com", mdns.TypeA, "192.0.2.102"},
		{"www.gstatic.com", mdns.TypeA, "192.0.2.101"}, {"cp.cloudflare.com", mdns.TypeAAAA, "2001:db8::101"},
		{"fake-flow.invalid", mdns.TypeTXT, "via-https"},
	} {
		got, err := fakeQuery(client, tc.host, tc.kind)
		if err != nil || got != tc.want {
			return nil, fmt.Errorf("Fake DNS test %s type %d got %q want %q: %v", tc.host, tc.kind, got, tc.want, err)
		}
	}
	if delta := f.count.Load() - before; delta != 5 {
		return nil, fmt.Errorf("expected exactly 5 DoH calls, got %d", delta)
	}
	return current, nil
}

func (f *dnsFixture) checkFakeFamilies(ipv6 bool, strategy string, allowA, allowAAAA bool) error {
	s, err := f.start(true, ipv6, strategy, "auto")
	if err != nil {
		return err
	}
	defer s.close()
	client, err := fakeStack()
	if err != nil {
		return err
	}
	defer client.Close()
	before := f.count.Load()
	for i, kind := range []uint16{mdns.TypeA, mdns.TypeAAAA} {
		answer, err := fakeQuery(client, "families.invalid", kind)
		ip, _ := netip.ParseAddr(answer)
		allowed := []bool{allowA, allowAAAA}[i]
		if err != nil || allowed && !config.FakeIPRanges[i].Contains(ip) || !allowed && answer != "" {
			return fmt.Errorf("Fake DNS IPv6=%v strategy %s type %d: %q %v", ipv6, strategy, kind, answer, err)
		}
	}
	if f.count.Load() != before {
		return errors.New("synthetic or filtered address query escaped to DoH")
	}
	txt, err := fakeQuery(client, "families.invalid", mdns.TypeTXT)
	if err != nil || txt != "via-https" || f.count.Load() != before+1 {
		return fmt.Errorf("non-address query failed under %s: %v", strategy, err)
	}
	return nil
}

func (f *dnsFixture) checkResolverModes() error {
	for _, invalid := range []string{"udp://", "udp://1.2.3.400", "tcp://user@server", "1.1.1.1:0",
		"udp://1.2.3.4/q", "tcp://example.invalid:65536", "127.1", "tls://[fe80::1%25system]"} {
		if dnsServer(invalid, "remote") != nil {
			return fmt.Errorf("invalid resolver accepted %q", invalid)
		}
	}
	for _, known := range []string{"1.1.1.1", "[::1]:5053", "2001:db8::1", "tls://dns.invalid",
		"quic://[2001:db8::1]", "udp://1.1.1.1:53", "tcp://name.invalid:54"} {
		remote, direct := dnsServer(known, "remote"), dnsServer(known, "domestic")
		if remote == nil || remote["detour"] != selectedTag || direct == nil || direct["detour"] != nil {
			return fmt.Errorf("resolver routing mismatch %s", known)
		}
	}
	if _, ok := readSettings(`{"ipv6Mode":"invalid"}`); ok {
		return errors.New("invalid family mode accepted")
	}
	for _, mode := range []string{"ipv4_only", "prefer_ipv4", "prefer_ipv6"} {
		s, ok := readSettings(`{"ipv6Mode":"` + mode + `"}`)
		if !ok || s.IPv6 != (mode != "ipv4_only") || s.clientStrategy("remote") != option.DomainStrategy(strategies[mode]) ||
			s.clientStrategy("domestic") != option.DomainStrategy(strategies[mode]) {
			return fmt.Errorf("global address priority mismatch %s", mode)
		}
	}
	// Verify group construction and routing without querying public DNS.
	defaults := `{"ipv6Mode":"ipv4_only","resolveDestination":true,"dns":"tcp://8.8.8.8","splitDns":true,"directDns":"alidns","dnsFallback":true,"bypassLAN":true}`
	s, code := openWithSettings(1, f.profile, "local", f.dir, defaults)
	if code != ok {
		return fmt.Errorf("default resolver group startup %d", code)
	}
	resolve := 0
	for _, rule := range s.proxies.router.Rules() {
		if rule.Action().Type() == "resolve" {
			resolve++
		}
	}
	s.close()
	if resolve != 1 {
		return fmt.Errorf("LAN entry should trigger a single resolve rule, got %d", resolve)
	}
	p := routingPolicy{routes: []fields{{"domain": []string{"early.invalid"}}, {"source_ip_cidr": []string{"192.0.2.0/24"}}}}
	p.resolveBeforeIP(settings{})
	if len(p.routes) != 2 {
		return errors.New("source-only rules should not trigger resolution")
	}
	p.loaded = map[string]policyTags{"mixed": {route: []string{"domains", "ips"}, dns: "domains"}}
	p.routes = append(p.routes, fields{"rule_set": []string{"domains"}}, fields{"rule_set": []string{"ips"}}, fields{"ip_is_private": true})
	p.resolveBeforeIP(settings{IPv6: true, IPv6Mode: "prefer_ipv6"})
	if len(p.routes) != 6 || p.routes[3]["action"] != "resolve" ||
		p.routes[3]["strategy"] != option.DomainStrategy(strategies["prefer_ipv6"]) {
		return errors.New("lookup must precede the first IP rule-set, not the domain-only rules")
	}
	// The production local transport is replaced by a scoped adapter in the fixture.
	s, code = openWithSettings(1, f.profile, "local", f.dir, `{"dns":"local","dnsFallback":true,"ipv6Mode":"ipv4_only"}`)
	if code != ok {
		return fmt.Errorf("local resolver startup %d", code)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
	defer cancel()
	answers, err := s.proxies.dns.Lookup(ctx, "loop.invalid", adapter.DNSQueryOptions{})
	s.close()
	if err != nil || len(answers) != 1 || answers[0].String() != "127.0.0.1" {
		return fmt.Errorf("physical DNS adapter failed %v %v", answers, err)
	}
	// A real TCP request through the selected HTTP proxy and UDP on the
	// independent direct transport. All listeners are loopback-only.
	tcp, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer tcp.Close()
	udp, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer udp.Close()
	for _, server := range []*mdns.Server{{Listener: tcp}, {PacketConn: udp}} {
		server.Handler = mdns.HandlerFunc(func(w mdns.ResponseWriter, q *mdns.Msg) {
			address := "192.0.2.77"
			if w.LocalAddr().Network() == "udp" {
				address = "192.0.2.78"
			}
			_ = w.WriteMsg(dns.FixedResponse(q.Id, q.Question[0], []netip.Addr{netip.MustParseAddr(address)}, 30))
		})
		go server.ActivateAndServe()
		defer server.Shutdown()
	}
	proxy, err := localProxy(tcp.Addr().String(), 'D', 0)
	if err != nil {
		return err
	}
	defer proxy.Close()
	profile := fmt.Sprintf(`{"outbounds":[{"type":"http","tag":"local","server":"127.0.0.1","server_port":%d}]}`, proxy.Addr().(*net.TCPAddr).Port)
	raw, _ := json.Marshal(fields{"dns": "tcp://" + tcp.Addr().String(), "directDns": udp.LocalAddr().String(),
		"splitDns": true, "dnsFallback": true, "ipv6Mode": "ipv4_only", "resolveDestination": true,
		"rules": []fields{{"enabled": true, "outbound": "direct", "domains": []string{"udp.invalid"}}}})
	s, code = openWithSettings(1, profile, "local", f.dir, string(raw))
	if code != ok {
		return fmt.Errorf("custom DNS startup %d", code)
	}
	defer s.close()
	for name, want := range map[string]string{"tcp.invalid": "192.0.2.77", "udp.invalid": "192.0.2.78"} {
		answers, err := s.proxies.dns.Lookup(ctx, name, adapter.DNSQueryOptions{})
		if err != nil || len(answers) != 1 || answers[0].String() != want {
			return fmt.Errorf("transport selection %s: %v %v", name, answers, err)
		}
	}
	fmt.Fprintln(output, "Local DNS adapter, proxied TCP DNS, direct UDP DNS, preset groups, global priority and deferred resolution passed")
	return nil
}

func testDNSVariants(root string) error {
	f := dnsFixture{dir: filepath.Join(root, "revision-fixture")}
	if err := testRevisions(f.dir); err != nil {
		return err
	}
	server := httptest.NewTLSServer(&f)
	defer server.Close()
	proxy, err := localProxy(strings.TrimPrefix(server.URL, "https://"), 'F', 0)
	if err != nil {
		return err
	}
	defer proxy.Close()
	f.url = server.URL
	f.profile = fmt.Sprintf(`{"outbounds":[{"type":"http","tag":"local","server":"127.0.0.1","server_port":%d}]}`, proxy.Addr().(*net.TCPAddr).Port)
	if err = f.checkResolverModes(); err != nil {
		return err
	}
	if err = f.checkStrategies(true, "prefer_ipv6", "prefer_ipv4", []string{"2001:db8::101", "192.0.2.101"}, []string{"192.0.2.102", "2001:db8::102"}); err != nil {
		return err
	}
	if err = f.checkStrategies(true, "ipv4_only", "ipv6_only", []string{"192.0.2.101"}, []string{"2001:db8::102"}); err != nil {
		return err
	}
	if err = f.checkStrategies(false, "ipv6_only", "prefer_ipv6", []string{"192.0.2.101"}, []string{"192.0.2.102"}); err != nil {
		return err
	}
	if (settings{}).guardFakeRanges(f.dir) {
		return errors.New("unexpected reserved ranges before Fake DNS opt-in")
	}
	fmt.Fprintln(output, "Versioned rules and independent IPv4/IPv6 lookup ordering and family filtering passed")
	previous, err := f.checkFake(nil)
	if err != nil {
		return err
	}
	if _, err = os.Stat(filepath.Join(f.dir, fakeCacheName)); err != nil {
		return errors.New("missing persisted fake IP mappings")
	}
	s, err := f.start(false, true, "auto", "auto")
	if err != nil {
		return err
	}
	for _, ip := range previous {
		meta := domainProbe("")
		meta.Destination.Addr = ip
		if routeDecision(s.proxies.router, meta) != "reject" {
			s.close()
			return errors.New("stale fake IP fell through to LAN bypass")
		}
	}
	if err = s.close(); err != nil {
		return err
	}
	if _, err = f.checkFake(previous); err != nil {
		return err
	}
	for _, tc := range []struct {
		ipv6     bool
		strategy string
		a, aaaa  bool
	}{
		{true, "auto", true, true}, {true, "ipv4_only", true, false}, {true, "ipv6_only", false, true},
		{false, "ipv6_only", true, false},
	} {
		if err = f.checkFakeFamilies(tc.ipv6, tc.strategy, tc.a, tc.aaaa); err != nil {
			return err
		}
	}
	fmt.Fprintln(output, "Fake DNS virtual A/AAAA, TCP domain restoration, cache restart, network refresh, stale rejection, ad and diagnostic exceptions passed")
	return nil
}
