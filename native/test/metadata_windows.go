package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"reflect"
	"strings"
	"sync/atomic"
	"time"

	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/hiddify/hiddify-core/v2/hcore"
)

// Every attempted CONNECT terminates here. No DNS request, credential,
// probe URL or payload goes to a real service in this fixture.
func testMetadata() error {
	for _, mode := range []string{config.ChainStatusUnblocker, config.ChainStatusExtraSecurity} {
		if err := testHopMetadata(mode); err != nil {
			return err
		}
	}
	if sites := hcore.HarmonyServiceSites(nil); len(sites) != 21 {
		return fmt.Errorf("service registry count %d", len(sites))
	}
	if hcore.HarmonyServiceSites([]string{"https://unexpected.invalid"}) != nil ||
		hcore.HarmonyServiceSites([]string{"ip_type", "ip_type"}) != nil {
		return errors.New("unexpected service request accepted")
	}
	sample := exitInfo(&hcore.ServiceCheckAddress{Ip: "2001:db8::1", CountryCode: "de", City: "Berlin", Org: "Test provider", Asn: "AS100"})
	if sample.Country != "DE" || sample.IP != "2001:db8::1" || sample.Org != "Test provider" || sample.City != "Berlin" || sample.ASN != "AS100" {
		return errors.New("exit projection lost fields")
	}
	for _, ip := range []string{"127.0.0.1", "169.254.0.1", "192.168.2.8", "198.18.9.6", "100.64.1.1", "::1", "fc00::42", "::ffff:10.0.0.4", "2001:db8::1"} {
		if publicServerIP(netip.MustParseAddr(ip)) {
			return errors.New("unsafe geolocation address")
		}
	}
	if metadataFailure(context.DeadlineExceeded) != "timeout" || metadataFailure(&net.DNSError{}) != "dns" {
		return errors.New("error category mismatch")
	}
	raw := siteAnswers(&hcore.ServiceCheckReport{Results: []*hcore.ServiceCheckResult{{
		Id: "ip_type", Detail: "private-token", Region: "de", Status: hcore.ServiceStatus_SERVICE_STATUS_AVAILABLE,
		Steps: []*hcore.ServiceCheckStep{{Url: "https://private-token", Excerpt: "private-token", Code: 200, DurationMs: 18}},
	}}})
	if data, _ := json.Marshal(raw); strings.Contains(string(data), "private") || raw[0].Region != "DE" || !strings.Contains(raw[0].Detail, "200") || raw[0].Status != 1 {
		return errors.New("unsafe service projection")
	}
	addr := &hcore.ServiceCheckAddress{Ip: "192.0.2.22", CountryCode: "US", Source: "ipquery.io", Datacenter: true, Vpn: true, RiskScore: 37}
	got := exitInfo(addr)
	if strings.Join(got.Kinds, ",") != "datacenter,vpn" || got.Risk == nil || *got.Risk != 37 ||
		serviceReason("originals only") != "originals" || serviceReason("private-token") != "" {
		return errors.New("unexpected IP type or service reason")
	}
	addr.Source = "cloudflare.com"
	if got = exitInfo(addr); len(got.Kinds) != 0 || got.Risk != nil {
		return errors.New("assigned IP type to a country-only fallback")
	}

	var accesses, wrong atomic.Int32
	var hold atomic.Bool
	listener := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		accesses.Add(1)
		if r.Method != "CONNECT" || (r.Host != "api.ipquery.io:443" && r.Host != "www.cloudflare.com:443") {
			wrong.Add(1)
		}
		if hold.Load() {
			select {
			case <-r.Context().Done():
			case <-time.After(650 * time.Millisecond):
			}
		}
		w.WriteHeader(http.StatusForbidden)
	}))
	defer listener.Close()
	port := listener.Listener.Addr().(*net.TCPAddr).Port
	profile := fmt.Sprintf(`{"outbounds":[{"type":"http","tag":"private-name","server":"127.0.0.1","server_port":%d,"username":"private-user","password":"private-secret"}]}`, port)
	query := func(q request) status {
		data, _ := json.Marshal(q)
		return command(string(data))
	}
	for _, hidden := range []bool{false, true} {
		answer := query(request{Op: "metadata", Index: 0, Content: profile, Hidden: hidden})
		if answer.Code != ok || answer.Meta == nil || answer.Meta.Protocol != "http" || answer.Meta.Warning != "insecure" || answer.Meta.Reason != "plaintext" {
			return errors.New("missing offline metadata")
		}
		data, _ := json.Marshal(answer)
		if strings.Contains(string(data), "private") || hidden && (answer.Meta.Port != 0 || answer.Meta.Server.IP != "") ||
			!hidden && (answer.Meta.Port != port || answer.Meta.Server.IP != "127.0.0.1") {
			return errors.New("metadata privacy mismatch")
		}
	}
	if query(request{Op: "services", Content: profile}).Code != badRequest || query(request{Op: "locate"}).Code != notConnected {
		return errors.New("unexpected offline check")
	}
	s, code := openWithSettings(1, profile, "private-name", os.TempDir(), "")
	if code != ok {
		return fmt.Errorf("metadata service startup code %d", code)
	}
	active = s
	defer func() { active = nil; s.close() }()
	local := query(request{Op: "metadata", Index: -1})
	if local.Code != ok || local.Meta == nil || local.Meta.Index != 0 || local.Meta.Port != port || local.Meta.Hop != "off" || local.Meta.Server.IP != "127.0.0.1" ||
		query(request{Op: "services", Sites: []string{"unexpected"}}).Code != badRequest || accesses.Load() != 0 {
		return errors.New("unexpected metadata or lookup before opt-in")
	}
	if query(request{Op: "services", Index: 1}).Code != missingNode || query(request{Op: "hopTest", Index: 0}).Code != unsupportedMode {
		return errors.New("invalid outbound accepted")
	}
	hold.Store(true)
	response := query(request{Op: "services", Index: -1, Sites: []string{"ip_type"}})
	if response.Code != ok || response.Meta == nil || !response.Meta.Running || query(request{Op: "locate"}).Code != busy {
		return errors.New("unexpected service scheduling")
	}
	query(request{Op: "inspectCancel", Index: -1})
	if query(request{Op: "inspectStatus", Index: -1}).Meta.Running {
		return errors.New("cancelled job still active")
	}
	// Simulate a deadline and an upstream error after an intermediate
	// address was reported. Both polling and reopening must see the error,
	// not a stale success or an empty, apparently successful result.
	for _, expired := range []bool{true, false} {
		seed := nodeMeta{Running: true, Exit: sample, Services: []siteAnswer{{ID: "ip_type"}}}
		duration := time.Second
		if expired {
			duration = -1
		}
		ctx, cancel := context.WithTimeout(context.Background(), duration)
		state := &s.inspection
		state.mu.Lock()
		state.generation++
		gen := state.generation
		state.running, state.pinned, state.cancel = true, 0, cancel
		state.entries[0] = seed
		state.mu.Unlock()
		// The invalid ID deterministically makes the core return an error
		// without dialing any destination when the context is still live.
		state.run(ctx, gen, "locate", []string{"unexpected"}, inspectionTarget{outbound: s.proxies.out[0]}, seed)
		cancel()
		for _, op := range []string{"inspectStatus", "metadata"} {
			m := query(request{Op: op, Index: 0}).Meta
			if m == nil || m.Running || m.Failure != "network" || !reflect.DeepEqual(m.Exit, nodeAddress{}) ||
				len(m.Services) != 1 || m.Services[0].Status != 5 || seed.Services[0].Status != 0 {
				return errors.New("missing inspection error or stale address after interrupted lookup")
			}
		}
	}
	for _, op := range []string{"locate", "services"} {
		s.inspection.mu.Lock()
		s.inspection.entries[0] = nodeMeta{Exit: sample, Failure: "network"}
		s.inspection.mu.Unlock()
		m := query(request{Op: op, Index: 0, Sites: []string{"ip_type"}}).Meta
		if m == nil || !m.Running || m.Failure != "" || !reflect.DeepEqual(m.Exit, nodeAddress{}) {
			return errors.New("retry retained previous exit address or inspection error")
		}
		query(request{Op: "inspectCancel", Index: 0})
	}
	hold.Store(false)
	for _, op := range []string{"services", "locate"} {
		answer := query(request{Op: op, Index: -1, Sites: []string{"ip_type"}})
		if answer.Code != ok || answer.Meta == nil || !answer.Meta.Running {
			return errors.New("pinned inspection did not start")
		}
		deadline := time.Now().Add(4 * time.Second)
		for answer.Meta.Running && time.Now().Before(deadline) {
			time.Sleep(10 * time.Millisecond)
			answer = query(request{Op: "inspectStatus", Index: -1})
			if answer.Code != ok || answer.Meta == nil {
				return errors.New("service polling failed")
			}
		}
		m := answer.Meta
		if m.Running || m.Index != 0 || len(m.Services) != 1 || m.Services[0].ID != "ip_type" || m.Services[0].Status != 5 || m.Exit.IP != "" || accesses.Load() < 2 || wrong.Load() != 0 {
			return fmt.Errorf("bad %s service result, calls=%d unexpected=%d", op, accesses.Load(), wrong.Load())
		}
		if op == "locate" && m.Failure != "lookup" {
			return errors.New("lookup failure hidden")
		}
	}
	if meta := query(request{Op: "metadata", Index: 0, Hidden: true}).Meta; meta.Port != 0 || meta.Server.IP != "" {
		return errors.New("cached address escaped redaction")
	}
	query(request{Op: "network"})
	if meta := query(request{Op: "metadata", Index: 0}).Meta; meta.Running || meta.Exit.IP != "" || len(meta.Services) != 0 || meta.Failure == "lookup" {
		return errors.New("stale exit data after an uplink change")
	}
	fmt.Fprintln(output, "Node metadata: private fields, protected profiles, 21 official services, pinned group, offline guard and cancellation passed")
	return nil
}

// The testController fixture supplies the process-local TLS root. The
// forwarder only accepts CONNECT to the exit, never to the test site.
func testHopMetadata(mode string) error {
	target := httptest.NewTLSServer(http.HandlerFunc(testHTTP))
	defer target.Close()
	proxy, err := localProxy(strings.TrimPrefix(target.URL, "https://"), 'I', 0)
	if err != nil {
		return err
	}
	defer proxy.Close()
	entry, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer entry.Close()
	var hits atomic.Int32
	go entryProxy(entry, proxy.Addr().String(), &hits)
	member := func(ln net.Listener, label string) string {
		return fmt.Sprintf(`{"outbounds":[{"type":"http","tag":"%s","server":"127.0.0.1","server_port":%d}]}`, label, ln.Addr().(*net.TCPAddr).Port)
	}
	// In unblocker mode the pinned proxy is the first hop. In extra-security
	// mode that same pinned proxy must be reached through the selected member.
	opts, _ := json.Marshal(fields{"chainStatus": mode, "chainProfileId": "extra", "mainProfileId": "primary", "chainNode": "fixed",
		"chainContent": member(proxy, "fixed"), "testUrl": target.URL + "/generate_204", "timeoutMs": 1500})
	s, code := openWithSettings(1, member(entry, "primary"), "primary", os.TempDir(), string(opts))
	if code != ok {
		return fmt.Errorf("metadata chain startup %s returned %d", mode, code)
	}
	active = s
	defer func() { active = nil; s.close() }()
	start := metadataCommand(request{Op: "hopTest", Index: 0})
	if start.Code != ok || start.Meta == nil || !start.Meta.Running {
		return errors.New("hop check did not start")
	}
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		answer := metadataCommand(request{Op: "inspectStatus", Index: 0})
		if answer.Code != ok || answer.Meta == nil {
			return errors.New("lost hop status")
		}
		m := answer.Meta
		if !m.Running {
			if m.Hop != "ready" || m.HopType != "http" || m.Port != entry.Addr().(*net.TCPAddr).Port ||
				(mode == config.ChainStatusExtraSecurity && (hits.Load() == 0 || m.HopDelay != 0)) ||
				(mode == config.ChainStatusUnblocker && (hits.Load() != 0 || m.HopDelay <= 0)) {
				return fmt.Errorf("unexpected hop result for %s (state=%s, delay=%d, through entry=%d)", mode, m.Hop, m.HopDelay, hits.Load())
			}
			return nil
		}
		time.Sleep(10 * time.Millisecond)
	}
	return errors.New("hop metadata timed out")
}
