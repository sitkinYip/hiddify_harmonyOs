package main

import (
	"bytes"
	"compress/zlib"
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

	mdns "github.com/miekg/dns"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/srs"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/dns"
	"github.com/sagernet/sing-box/option"
	rules "github.com/sagernet/sing-box/route/rule"
	M "github.com/sagernet/sing/common/metadata"
)

const sampleSet = `{"version":3,"rules":[{"domain_suffix":["external.invalid","doubleclick.net.cn"],"ip_cidr":"198.51.100.0/24"}]}`

func routeDecision(router adapter.Router, meta adapter.InboundContext) string {
	for _, r := range router.Rules() {
		meta.ResetRuleCache()
		if !r.Match(&meta) || !adapter.IsFinalAction(r.Action()) {
			continue
		}
		if a, ok := r.Action().(*rules.RuleActionRoute); ok {
			return a.Outbound
		}
		return r.Action().Type()
	}
	return ""
}

func verifyRegionalRoutes(root string) error {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	for _, code := range []string{"ir", "ru", "af", "tr", "br", "id", "other"} {
		var policy routingPolicy
		s := settings{CNDirect: true, RouteRegion: code}
		if !policy.compile(ctx, s, filepath.Dir(root), "domestic") || len(policy.loaded) != len(bundledRules[code]) {
			return fmt.Errorf("wrong geography for %s", code)
		}
		for _, file := range bundledRules[code] {
			if len(policy.loaded[file].route) == 0 {
				return fmt.Errorf("missing route for %s", file)
			}
		}
		if code == "other" {
			if len(policy.dns) != 1 {
				return errors.New("Other still has regional DNS")
			}
		} else if len(policy.dns) < 2 || policy.dns[1]["server"] != "domestic" {
			return fmt.Errorf("missing regional resolver for %s", code)
		}
	}
	for _, bad := range []settings{{RouteRegion: "../cn"}, {RouteRegion: "ads"},
		{LibraryRevisions: map[string]string{"ir": "../unsafe"}},
		{LibraryRevisions: map[string]string{"invalid": "5b5b3fc8-9ca5-405d-b01a-2ac67daf58ac"}}} {
		if bad.validRuleSets() {
			return errors.New("untrusted revision or region accepted")
		}
	}
	for _, group := range []string{"system", "ads"} {
		var policy routingPolicy
		s := settings{SystemDirect: group == "system", BlockAds: group == "ads"}
		if !policy.compile(ctx, s, filepath.Dir(root), "domestic") || len(policy.loaded) != len(bundledRules[group]) {
			return fmt.Errorf("missing rules for %s", group)
		}
		for _, file := range bundledRules[group] {
			tags := policy.loaded[file]
			if len(tags.route) == 0 || (tags.dns != "") != strings.HasPrefix(file, "geosite-") {
				return fmt.Errorf("incorrect IP vs domain routing for %s", file)
			}
		}
	}
	fmt.Fprintln(output, "Builtins: seven regions, Other, HarmonyOS and seven ad/threat lists verified")
	return nil
}

func routingFixtures(root string) error {
	var names []string
	for _, files := range bundledRules {
		names = append(names, files...)
	}
	for _, name := range names {
		data, err := os.ReadFile(filepath.Join(os.Getenv("HIDDIFY_TEST_RULES"), name))
		if err != nil {
			return err
		}
		if !validateRuleSource(data, true) || validateRuleSource(data[:len(data)-1], true) ||
			validateRuleSource(append(data, 0), true) {
			return fmt.Errorf("SRS framing validation failed for %s", name)
		}
		if err := os.WriteFile(filepath.Join(root, name), data, 0600); err != nil {
			return err
		}
	}
	if err := verifyRegionalRoutes(root); err != nil {
		return err
	}
	if !validateRuleSource([]byte(sampleSet), false) {
		return errors.New("valid JSON rules rejected")
	}
	if err := os.WriteFile(filepath.Join(root, "mixed.json"), []byte(sampleSet), 0600); err != nil {
		return err
	}
	for _, row := range []string{`{}`, `{"ip_cidr":[null]}`, `{"domain_regex":["["]}`, `{"domain_suffix":"."}`,
		`{"domain":"example.org","action":"route"}`, `{"package_name":"x"}`, `{"domain":"a","invert":true}`,
		`{"type":"logical","rules":[]}`, `{"domain":"x","process_path":"y"}`, `{"domain":"a","port":80}`} {
		if validateRuleSource([]byte(`{"version":3,"rules":[`+row+`]}`), false) {
			return fmt.Errorf("unsupported match accepted %s", row)
		}
	}
	for _, reject := range []bool{false, true} {
		row := jsonMatchers([]byte(`{"version":3,"rules":[{"domain":"proxy.invalid","ip_cidr":"192.0.2.23"}]}`))[0].DefaultOptions
		if reject {
			row.PackageName = []string{"test"}
		}
		var packed bytes.Buffer
		err := srs.Write(&packed, option.PlainRuleSet{Rules: []option.HeadlessRule{{Type: C.RuleTypeDefault, DefaultOptions: row}}}, C.RuleSetVersionCurrent)
		if err != nil || validateRuleSource(packed.Bytes(), true) == reject {
			return errors.New("compiled SRS matcher whitelist failed")
		}
		if !reject {
			if err := os.WriteFile(filepath.Join(root, "user.srs"), packed.Bytes(), 0600); err != nil {
				return err
			}
		}
	}
	// A matcher claiming an unbounded bit array must fail before upstream allocation.
	for _, inflated := range [][]byte{{1, 0, 2, 1, 0xff, 0xff, 0xff, 0xff, 0x7f}, make([]byte, maxRuleDecoded+1)} {
		var z bytes.Buffer
		z.WriteString("SRS\x01")
		w := zlib.NewWriter(&z)
		_, _ = w.Write(inflated)
		_ = w.Close()
		if validateRuleSource(z.Bytes(), true) {
			return errors.New("invalid SRS length accepted")
		}
	}
	for _, value := range []string{"http://host/path", "https://user:pw@host", "https://host:65536/path", "https://host?x", "https://host#x", "https://bad..name", "missing"} {
		if dnsServer(value, "remote") != nil {
			return errors.New("invalid resolver accepted")
		}
	}
	if dnsServer("https://doh.invalid/custom", "domestic")["domain_resolver"] != "bootstrap" ||
		dnsServer("https://doh.invalid/custom", "remote")["detour"] != selectedTag ||
		dnsServer("https://[2001:db8::1]:8443/dns-query", "domestic") == nil {
		return errors.New("DoH hostname or IPv6 configuration rejected")
	}
	for _, name := range []string{"../rules/foo.json", "x/y.srs", "file.bin", "..srs", "foo.JSON"} {
		if (settings{RuleSets: []policySet{{File: name, Outbound: "proxy"}}}).validRuleSets() {
			return errors.New("invalid rule filename accepted")
		}
	}
	for _, r := range []routeRule{{Outbound: "direct", DomainRegexes: []string{"("}}, {Outbound: "proxy", SourcePorts: []string{"100:90"}},
		{Outbound: "direct", SourceIPCidrs: []string{"bad"}}, {Outbound: "block", Protocols: []string{"unknown"}}} {
		if _, valid := r.compile(); valid {
			return errors.New("invalid manual matcher accepted")
		}
	}
	return nil
}

func testRouting() error {
	dir, err := os.MkdirTemp("", "hdy-loopback-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	root := filepath.Join(dir, "rules")
	if err = os.Mkdir(root, 0700); err != nil {
		return err
	}
	if err = routingFixtures(root); err != nil {
		return err
	}
	if err = testDNSVariants(dir); err != nil {
		return err
	}
	for _, s := range []settings{{RuleDir: dir}, {RuleSets: []policySet{{Enabled: true, File: "missing.srs", Outbound: "direct"}}}} {
		if new(routingPolicy).compile(context.Background(), s, dir, "remote") {
			return errors.New("unexpected rule path accepted")
		}
	}
	fmt.Fprintln(output, "JSON and SRS preflight, built-in resources, corrupt inputs and private directory checks passed")
	var queries atomic.Int32
	doh := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if req.URL.Path == "/generate_204" {
			w.WriteHeader(204)
			return
		}
		body, err := io.ReadAll(req.Body)
		var q mdns.Msg
		if err != nil || q.Unpack(body) != nil || len(q.Question) != 1 {
			w.WriteHeader(400)
			return
		}
		queries.Add(1)
		ip := "192.0.2.101"
		if req.URL.Path == "/domestic" {
			ip = "192.0.2.102"
		} else if req.URL.Path != "/remote" {
			w.WriteHeader(404)
			return
		}
		reply := dns.FixedResponse(q.Id, q.Question[0], []netip.Addr{netip.MustParseAddr(ip)}, 60)
		raw, _ := reply.Pack()
		w.Header().Set("Content-Type", "application/dns-message")
		_, _ = w.Write(raw)
	}))
	defer doh.Close()
	listener, err := localProxy(strings.TrimPrefix(doh.URL, "https://"), 'R', 0)
	if err != nil {
		return err
	}
	defer listener.Close()
	profile := fmt.Sprintf(`{"outbounds":[{"type":"http","tag":"local","server":"127.0.0.1","server_port":%d}]}`, listener.Addr().(*net.TCPAddr).Port)
	if err := testGeoCoverage(profile, dir, doh.URL); err != nil {
		return err
	}
	// Model the app-created diagnostics directory during both reloads.
	if err := os.MkdirAll(logPath(dir), 0700); err != nil {
		return err
	}
	if err := testMixedRuleGroups(dir, doh.URL, output); err != nil {
		return err
	}
	raw, _ := json.Marshal(fields{
		"dns": doh.URL + "/remote", "directDns": doh.URL + "/domestic", "splitDns": true,
		"testUrl": doh.URL + "/generate_204", "ruleDir": root, "cnDirect": true, "blockAds": true,
		"ruleSets": []fields{
			{"enabled": false, "file": "missing.srs", "outbound": "direct"},
			{"enabled": true, "file": "mixed.json", "outbound": "direct"},
			{"enabled": true, "file": "user.srs", "outbound": "proxy"},
		},
		"rules": []fields{
			{"enabled": true, "outbound": "proxy", "domains": []string{"www.baidu.com", "exception.external.invalid"}},
			{"enabled": true, "outbound": "direct", "domains": []string{"manual.c.mi.com"}},
			{"enabled": true, "outbound": "block", "domainRegexes": []string{`^ads[0-9]+\.external\.invalid$`}},
			{"enabled": true, "outbound": "proxy", "domains": []string{"conditional.example.cn"}, "ports": []string{"8443"}},
			{"enabled": true, "outbound": "block", "sourceIpCidrs": []string{"192.0.2.0/24"}, "sourcePorts": []string{"90:100"}, "protocols": []string{"tls"}},
		},
	})
	s, code := openWithSettings(1, profile, "local", dir, string(raw))
	if code != ok {
		return fmt.Errorf("routing session failed, code %d", code)
	}
	defer s.close()
	// Snapshots are session-owned, not watched. A hot reload must retire
	// the old generation and keep the current generation after it returns.
	pattern := filepath.Join(root, ".session-*.srs")
	before, err := filepath.Glob(pattern)
	if err != nil || len(before) == 0 {
		return errors.New("missing initial binary rule snapshots")
	}
	active = s
	reloaded := reloadPolicy(string(raw))
	active = nil
	if reloaded != ok {
		return fmt.Errorf("binary rule hot reload failed, code %d", reloaded)
	}
	time.Sleep(150 * time.Millisecond)
	after, err := filepath.Glob(pattern)
	if err != nil || len(after) != len(before) {
		return fmt.Errorf("binary snapshot count changed from %d to %d", len(before), len(after))
	}
	for _, file := range before {
		if _, err := os.Stat(file); !os.IsNotExist(err) {
			return errors.New("obsolete binary rule snapshot not released")
		}
	}
	fmt.Fprintln(output, "Hot reload: replaced binary rule snapshots, only current generation retained")
	if err := os.Remove(filepath.Join(root, "mixed.json")); err != nil {
		return err
	}
	for _, tc := range []struct{ host, ip, protocol, want string }{
		{"www.baidu.com", "223.5.5.5", "", "proxy"},
		{"test.example.cn", "192.0.2.1", "", "direct"},
		{"www.zhihu.com", "192.0.2.1", "", "direct"},
		{"www.qq.com", "192.0.2.1", "", "direct"},
		{"manual.c.mi.com", "192.0.2.1", "", "direct"},
		{"www.ru.ccb.com", "192.0.2.1", "", "proxy"},
		{"shortconn.im.qcloud.com", "192.0.2.1", "", "proxy"},
		{"shortconn.im.qcloud.com", "223.5.5.5", "", "direct"},
		{"", "223.5.5.5", "", "direct"},
		{"ad.qq.com", "223.5.5.5", "", "block"},
		{"ad.weixin.qq.com", "223.5.5.5", "", "block"},
		{"exception.external.invalid", "192.0.2.1", "", "proxy"},
		{"ads12.external.invalid", "198.51.100.1", "", "block"},
		{"host.external.invalid", "192.0.2.1", "", "direct"},
		{"", "198.51.100.3", "", "direct"},
		{"proxy.invalid", "223.5.5.5", "", "proxy"},
		{"", "192.0.2.23", "", "proxy"},
		{"", "198.51.100.3", "tls", "block"},
	} {
		meta := adapter.InboundContext{Inbound: "vpn", Destination: M.ParseSocksaddr(tc.ip + ":443"), Source: M.ParseSocksaddr("192.0.2.1:92"), Network: "tcp", Protocol: tc.protocol, Domain: tc.host, IPVersion: 4}
		found := routeDecision(s.proxies.router, meta)
		if found != map[string]string{"block": "reject", "proxy": selectedTag, "direct": directTag}[tc.want] {
			return fmt.Errorf("route %s %s %s got %q want %s", tc.host, tc.ip, tc.protocol, found, tc.want)
		}
	}
	ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
	defer cancel()
	for _, tc := range []struct{ host, want string }{
		{"ads12.external.invalid", ""}, {"ad.qq.com", ""},
		{"ad.weixin.qq.com", ""}, {"ad.doubleclick.net", ""},
		{"www.baidu.com", "192.0.2.101"}, {"test.example.cn", "192.0.2.102"},
		{"unmatched.invalid", "192.0.2.101"}, {"host.external.invalid", "192.0.2.102"},
		{"exception.external.invalid", "192.0.2.101"}, {"proxy.invalid", "192.0.2.101"},
		{"conditional.example.cn", "192.0.2.101"},
		{"www.qq.com", "192.0.2.102"}, {"manual.c.mi.com", "192.0.2.102"},
		{"www.c.mi.com", "192.0.2.101"}, {"ru.ccb.com", "192.0.2.101"}, {"shortconn.im.qcloud.com", "192.0.2.101"},
	} {
		before := queries.Load()
		q := new(mdns.Msg).SetQuestion(tc.host+".", mdns.TypeA)
		r, err := s.proxies.dns.Exchange(ctx, q, adapter.DNSQueryOptions{})
		if err != nil || r == nil {
			return fmt.Errorf("DNS %s error %v", tc.host, err)
		}
		if tc.want == "" {
			if r.Rcode != mdns.RcodeNameError || queries.Load() != before {
				return fmt.Errorf("blocked query was forwarded for %s", tc.host)
			}
		} else if len(r.Answer) != 1 || r.Answer[0].(*mdns.A).A.String() != tc.want {
			return fmt.Errorf("DNS %s got %v want %s", tc.host, r.Answer, tc.want)
		}
	}
	fmt.Fprintln(output, "CN domain/IP, ad rejection without upstream DNS, rule priority, source matching and two HTTPS resolvers passed")
	return nil
}

func testMixedRuleGroups(dir, url string, output io.Writer) error {
	var outs []fields
	for i, name := range []string{"Main", "East 1", "East 2", "West 1", "West 2"} {
		listener, err := localProxy(strings.TrimPrefix(url, "https://"), byte('A'+i), time.Duration([]int{0, 200, 35, 80, 160}[i])*time.Millisecond)
		if err != nil {
			return err
		}
		defer listener.Close()
		outs = append(outs, fields{"type": "http", "tag": name, "server": "127.0.0.1", "server_port": listener.Addr().(*net.TCPAddr).Port})
	}
	profile, _ := json.Marshal(fields{"outbounds": outs})
	doc := fields{
		"dns": url + "/remote", "directDns": url + "/domestic", "splitDns": true, "testUrl": url + "/generate_204",
		"keepTop": fields{"count": 1}, "bypassLan": true, "systemDirect": true, "blockQuic": true,
		"ruleSets": []fields{{"file": "mixed.json", "enabled": true, "outbound": "direct"}},
		"rules": []fields{
			{"id": "drop", "outbound": "block", "enabled": true, "ruleSets": []string{"mixed.json"}, "ports": []string{"8443"}},
			{"id": "east", "outbound": "proxy", "enabled": true, "proxyFilter": "^east ", "domains": []string{"east.invalid"}},
			{"id": "west", "outbound": "proxy", "enabled": true, "proxyFilter": "West", "domains": []string{"west.invalid"}},
			{"id": "backup", "outbound": "proxy", "enabled": true, "proxyFilter": "missing", "domains": []string{"other.invalid"}},
			{"id": "fragment", "outbound": "direct_with_fragment", "enabled": true, "domains": []string{"tricks.invalid"}},
		},
		"ruleChoices": []fields{{"filter": "West", "mode": "node", "node": "West 2"}},
	}
	raw, _ := json.Marshal(doc)
	s, code := openWithSettings(1, string(profile), "Main", dir, string(raw))
	if code != ok {
		return fmt.Errorf("mixed groups start %d", code)
	}
	active = s
	defer func() { active = nil; s.close() }()
	if s.journal == nil {
		return errors.New("mixed groups missing live journal")
	}
	for _, sample := range []struct{ host, want string }{
		{"west.invalid", "reject"}, {"other.invalid", "reject"}, {"push.hicloud.com", directTag},
	} {
		got := routeDecision(s.proxies.router, adapter.InboundContext{Inbound: "vpn", Destination: M.ParseSocksaddr("192.0.2.1:443"), Source: M.ParseSocksaddr("192.0.2.2:32123"), Network: "udp", Domain: sample.host, IPVersion: 4, Protocol: "quic"})
		if got != sample.want {
			return fmt.Errorf("unexpected QUIC route for %s: %s", sample.host, got)
		}
	}
	status, err := awaitResults()
	if err != nil {
		return err
	}
	east := s.proxies.rulePools["^east"]
	if status.Active != 0 || len(s.proxies.rulePools) != 2 || east == nil || len(east.members) != 2 {
		return fmt.Errorf("incorrect group count or main selection")
	}
	match := func(domain, port string) string {
		return routeDecision(s.proxies.router, adapter.InboundContext{Inbound: "vpn", Destination: M.ParseSocksaddr("192.0.2.1:" + port), Source: M.ParseSocksaddr("192.0.2.2:32123"), Network: "tcp", Domain: domain, IPVersion: 4})
	}
	for _, tc := range []struct{ domain, port, want string }{
		{"test.external.invalid", "8443", "reject"}, {"test.external.invalid", "443", directTag},
		{"other.invalid", "443", selectedTag}, {"tricks.invalid", "443", fragmentTag}, {"push.hicloud.com", "443", directTag},
		{"west.invalid", "443", nodeTag(4)}, {"east.invalid", "443", east.target},
	} {
		if got := match(tc.domain, tc.port); got != tc.want {
			return fmt.Errorf("mixed match %s %s got %q want %q", tc.domain, tc.port, got, tc.want)
		}
	}
	for _, sample := range []struct {
		host string
		want byte
	}{{"east.invalid", 'C'}, {"west.invalid", 'E'}} {
		out, found := s.running.Instance().Box().Outbound().Outbound(match(sample.host, "8080"))
		if !found {
			return errors.New("missing rule pool")
		}
		ctx, cancel := context.WithTimeout(context.Background(), time.Second*3)
		defer cancel()
		conn, err := out.DialContext(ctx, "tcp", M.ParseSocksaddr("192.0.2.1:8080"))
		if err != nil {
			return fmt.Errorf("group dial failed: %v", err)
		}
		conn.SetDeadline(time.Now().Add(time.Second * 2))
		conn.Write([]byte{1})
		var reply [1]byte
		_, err = io.ReadFull(conn, reply[:])
		conn.Close()
		if err != nil || reply[0] != sample.want {
			return fmt.Errorf("wrong rule group member %s got %q expected %q: %v", sample.host, reply[0], sample.want, err)
		}
	}
	doc["ruleOrder"] = []string{"set:mixed.json", "rule:drop"}
	raw, _ = json.Marshal(doc)
	if code := reloadPolicy(string(raw)); code != ok || match("test.external.invalid", "8443") != directTag {
		return fmt.Errorf("mixed rule hot reload failed %d", code)
	}
	fmt.Fprintln(output, "Mixed routing: overlapping set references, order reload, system bypass, direct TLS, independent automatic and pinned proxy sockets with Keep Top passed")
	return nil
}
