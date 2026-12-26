package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/hiddify/hiddify-core/v2/hcore"
	"github.com/pion/stun/v3"
)

type checkAddress struct {
	Source     string `json:"source,omitempty"`
	IP         string `json:"ip"`
	Country    string `json:"country"`
	ASN        int    `json:"asn"`
	Org        string `json:"org"`
	City       string `json:"city"`
	Region     string `json:"region"`
	Zone       string `json:"zone"`
	Network    string `json:"network"`
	Registered string `json:"registered"`
	Port       int    `json:"port,omitempty"`
}

type netTarget struct {
	Name   string `json:"name"`
	Status int    `json:"status"`
	Time   int64  `json:"time"`
	Reason string `json:"reason"`
}
type netResult struct {
	ID      int         `json:"id"`
	Status  int         `json:"status"`
	Targets []netTarget `json:"targets"`
}
type checkReport struct {
	Done       bool           `json:"done"`
	Error      bool           `json:"error"`
	Progress   int            `json:"progress"`
	Results    []netResult    `json:"results,omitempty"`
	Suggestion int            `json:"suggestion"`
	V4         *checkAddress  `json:"v4,omitempty"`
	V6         *checkAddress  `json:"v6,omitempty"`
	Fallback   *checkAddress  `json:"fallback,omitempty"`
	Preferred  string         `json:"preferred"`
	Alternate  string         `json:"alternate"`
	DNS        []checkAddress `json:"dns,omitempty"`
	Seen       []checkAddress `json:"seen,omitempty"`
	Configured *checkAddress  `json:"configured,omitempty"`
	RTC        []checkAddress `json:"rtc,omitempty"`
	Peers      []checkAddress `json:"peers,omitempty"`
}

// One foreground job in the UI process. The VPN extension only handles the
// explicitly requested direct baseline, with the running service's lifetime.
var foregroundCheck checkJob

type checkJob struct {
	mu         sync.Mutex
	generation uint64
	cancel     context.CancelFunc
	report     *checkReport
}

func (j *checkJob) stop() {
	j.mu.Lock()
	defer j.mu.Unlock()
	j.generation++
	if j.cancel != nil {
		j.cancel()
		j.cancel = nil
	}
	j.report = nil
}

func (j *checkJob) snapshot() *checkReport {
	j.mu.Lock()
	defer j.mu.Unlock()
	return j.report
}

func (j *checkJob) start(parent context.Context, q request) {
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.cancel != nil {
		j.cancel()
	}
	ctx, cancel := context.WithTimeout(parent, 50*time.Second)
	j.cancel = cancel
	j.generation++
	gen := j.generation
	j.report = &checkReport{}
	// Publish immutable snapshots. No external I/O or callbacks under the job lock.
	emit := func(r checkReport) {
		j.mu.Lock()
		defer j.mu.Unlock()
		if gen == j.generation {
			j.report = &r
		}
	}
	go func() {
		defer cancel()
		defer func() {
			if recover() != nil {
				emit(checkReport{Done: true, Error: true})
			}
		}()
		switch q.Op {
		case "networkCheck":
			err := hcore.HarmonyNetworkCheck(ctx, func(r *hcore.NetworkCheckReport) error {
				emit(networkSummary(r))
				return ctx.Err()
			})
			if err != nil {
				emit(checkReport{Done: true, Error: true})
			}
		case "directStart":
			var v4, v6 *checkAddress
			var wg sync.WaitGroup
			wg.Go(func() { v4 = directBaseline(ctx, "4") })
			wg.Go(func() { v6 = directBaseline(ctx, "6") })
			wg.Wait()
			emit(checkReport{Done: true, V4: v4, V6: v6, Error: v4 == nil && v6 == nil})
		case "leakCheck":
			runLeak(ctx, q.Target, emit)
		case "torrentCheck":
			body := checkFetch(ctx, "https://ipleak.net/?thash="+q.ID+"&details=0")
			emit(checkReport{Done: true, Error: len(body) == 0, Peers: parsePeers(body)})
		}
	}()
}

var hashPattern = regexp.MustCompile("^[0-9a-f]{40}$")

func checkCommand(q request) status {
	reply := emptyStatus(0)
	j := &foregroundCheck
	ctx := context.Background()
	direct := strings.HasPrefix(q.Op, "direct")
	if direct {
		lifecycle.Lock()
		defer lifecycle.Unlock()
		if active == nil || active.running == nil || active.nodes == nil {
			return reply.withCode(notConnected)
		}
		j = &active.directCheck
		ctx = active.running.Instance().Context()
	}
	switch q.Op {
	case "checkCancel", "directCancel":
		j.stop()
		return reply
	case "checkStatus", "directStatus":
	case "networkCheck", "directStart", "leakCheck", "torrentCheck":
		if q.Op == "torrentCheck" && !hashPattern.MatchString(q.ID) {
			return reply.withCode(badRequest)
		}
		j.start(ctx, q)
	default:
		return reply.withCode(badRequest)
	}
	r := j.snapshot()
	if r == nil {
		return reply.withCode(cancelled)
	}
	if direct {
		data, _ := json.Marshal(r)
		reply.Direct = string(data)
	} else {
		reply.Check = r
	}
	return reply
}

func networkSummary(r *hcore.NetworkCheckReport) checkReport {
	result := checkReport{Done: r.Done, Suggestion: int(r.Suggestion)}
	for _, probe := range r.Results {
		item := netResult{ID: int(probe.Id), Status: int(probe.Status)}
		for _, t := range probe.Targets {
			// Discard raw system errors which can include a local address.
			reason := ""
			if t.Status == 2 {
				reason = "wrong"
			} else if t.Status == 3 {
				if strings.Contains(t.Detail, "time") {
					reason = "timeout"
				} else {
					reason = "failed"
				}
			}
			if t.Status != 0 {
				result.Progress++
			}
			name := t.Name
			if strings.HasSuffix(name, ".sslip.io") {
				name = "*.sslip.io"
			}
			item.Targets = append(item.Targets, netTarget{name, int(t.Status), t.DurationMs, reason})
		}
		result.Results = append(result.Results, item)
	}
	return result
}

// The app process is covered by the real HarmonyOS VPN. Never substitute a
// standalone node dialer or a local SOCKS service for these measurements.
func checkFetch(parent context.Context, endpoint string) []byte {
	return fetchFamily(parent, endpoint, "")
}

func fetchFamily(parent context.Context, endpoint, family string) []byte {
	ctx, cancel := context.WithTimeout(parent, 12*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return nil
	}
	transport := &http.Transport{DisableKeepAlives: true, ForceAttemptHTTP2: true}
	if family != "" {
		transport.DialContext = func(ctx context.Context, _, addr string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "tcp"+family, addr)
		}
	}
	client := http.Client{Transport: transport,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	rsp, err := client.Do(req)
	if err != nil {
		return nil
	}
	defer rsp.Body.Close()
	if rsp.StatusCode != 200 {
		return nil
	}
	data, err := io.ReadAll(io.LimitReader(rsp.Body, (384<<10)+1))
	if err != nil || len(data) > 384<<10 {
		return nil
	}
	return data
}

func validCheckIP(input string) string {
	ip, err := netip.ParseAddr(input)
	if err != nil || !publicServerIP(ip) {
		return ""
	}
	return ip.Unmap().String()
}

func parseCheckGeo(body []byte) *checkAddress {
	var row map[string]any
	if json.Unmarshal(body, &row) != nil {
		return nil
	}
	text := func(keys ...string) string {
		for _, key := range keys {
			if v, ok := row[key].(string); ok && v != "" {
				return locationField(v)
			}
		}
		return ""
	}
	ip := validCheckIP(text("ip"))
	if ip == "" {
		return nil
	}
	asn := 0
	for _, key := range []string{"asn", "as_number", "asnumber"} {
		v := strings.TrimPrefix(strings.ToUpper(fmt.Sprint(row[key])), "AS")
		if n, err := strconv.ParseUint(strings.SplitN(v, " ", 2)[0], 10, 32); err == nil && n != 0 {
			asn = int(n)
			break
		}
	}
	a := &checkAddress{IP: ip, Country: countryField(text("country_code", "country")), ASN: asn,
		Org: text("isp_name", "organization", "org", "isp", "asn_organization"), City: text("city_name", "city"),
		Region: text("region_name", "region"), Registered: countryField(text("registered_country_code"))}
	for _, key := range []string{"time_zone", "timezone"} {
		if tz, ok := row[key].(string); ok && len(tz) < 65 && !strings.ContainsAny(tz, "?#@\\\r\n") {
			a.Zone = tz
			break
		}
	}
	if cidr, ok := row["as_network"].(string); ok {
		if p, err := netip.ParsePrefix(cidr); err == nil {
			a.Network = p.String()
		}
	}
	return a
}
func checkGeo(ctx context.Context, endpoint string) *checkAddress {
	return parseCheckGeo(checkFetch(ctx, endpoint))
}

func parseTraceAddress(body []byte) *checkAddress {
	var ip, country string
	for _, line := range strings.Split(string(body), "\n") {
		key, value, _ := strings.Cut(strings.TrimSpace(line), "=")
		switch key {
		case "ip":
			if ip != "" {
				return nil
			}
			ip = validCheckIP(value)
			if ip == "" {
				return nil
			}
		case "loc":
			country = countryField(value)
		}
	}
	if ip == "" {
		return nil
	}
	return &checkAddress{IP: ip, Country: country, Source: "Cloudflare"}
}

// A VPN can carry an IPv6 connection over IPv4 and vice versa. Check the
// address the destination actually saw, not just the local socket family.
func matchesFamily(a *checkAddress, family string) bool {
	if a == nil {
		return false
	}
	ip, err := netip.ParseAddr(a.IP)
	return err == nil && ((family == "4" && ip.Unmap().Is4()) || (family == "6" && ip.Unmap().Is6()))
}

func traceFamily(ctx context.Context, family string) *checkAddress {
	literal := "1.1.1.1"
	if family == "6" {
		literal = "[2606:4700:4700::1111]"
	}
	for _, host := range []string{"www.cloudflare.com", literal} {
		if ctx.Err() != nil {
			return nil
		}
		sub, cancel := context.WithTimeout(ctx, 4*time.Second)
		body := fetchFamily(sub, "https://"+host+"/cdn-cgi/trace", family)
		cancel()
		if a := parseTraceAddress(body); matchesFamily(a, family) {
			return a
		}
	}
	return nil
}

// Only called from the protected VPN extension after explicit confirmation.
func directBaseline(ctx context.Context, family string) *checkAddress {
	sub, cancel := context.WithTimeout(ctx, 4*time.Second)
	addr := parseCheckGeo(fetchFamily(sub, "https://api.ip.sb/geoip", family))
	cancel()
	if matchesFamily(addr, family) {
		addr.Source = "ip.sb"
		return addr
	}
	if a := traceFamily(ctx, family); a != nil {
		return a
	}
	if ctx.Err() == nil {
		if ip := checkSTUN(ctx, family); ip != "" && matchesFamily(&checkAddress{IP: ip}, family) {
			return &checkAddress{IP: ip, Source: "STUN"}
		}
	}
	return nil
}

func exitFamily(ctx context.Context, family string) *checkAddress {
	if addr := checkGeo(ctx, "https://ipv"+family+".ipleak.net/json/"); matchesFamily(addr, family) {
		return addr
	}
	if addr := traceFamily(ctx, family); addr != nil {
		a := enrichCheckIP(ctx, addr.IP)
		if a != nil && a.ASN != 0 {
			a.Source = addr.Source
			return a
		}
		return addr
	}
	return nil
}

func enrichCheckIP(ctx context.Context, ip string) *checkAddress {
	ip = validCheckIP(ip)
	if ip == "" {
		return nil
	}
	a := checkGeo(ctx, "https://api.ip.sb/geoip/"+ip)
	if a != nil && a.IP == ip {
		return a
	}
	return &checkAddress{IP: ip}
}
func ipLayer(ctx context.Context, host string) string {
	var layer struct {
		Layer string `json:"iplayer"`
	}
	if json.Unmarshal(checkFetch(ctx, "https://"+host+"/iplayer/"), &layer) == nil &&
		(layer.Layer == "IPv4" || layer.Layer == "IPv6") {
		return layer.Layer
	}
	return ""
}

func configuredResolver(ctx context.Context, dns string) *checkAddress {
	if preset, found := resolvers[dns]; found {
		return enrichCheckIP(ctx, preset[0])
	}
	u, err := url.Parse(dns)
	if err != nil || u.Scheme != "https" || u.User != nil || u.Hostname() == "" {
		return nil
	}
	host := u.Hostname()
	if _, err := netip.ParseAddr(host); err == nil {
		return enrichCheckIP(ctx, host)
	}
	// Resolve through the VPN, without sending the DoH URL or private
	// endpoint name to a third-party IP lookup service.
	ips, _ := net.DefaultResolver.LookupNetIP(ctx, "ip", host)
	for _, ip := range ips {
		if publicServerIP(ip) {
			return enrichCheckIP(ctx, ip.String())
		}
	}
	return nil
}

func runLeak(ctx context.Context, dns string, emit func(checkReport)) {
	answers := make(chan func(*checkReport), 7)
	go func() {
		v := exitFamily(ctx, "4")
		answers <- func(r *checkReport) { r.V4 = v }
	}()
	go func() {
		v := exitFamily(ctx, "6")
		answers <- func(r *checkReport) { r.V6 = v }
	}()
	go func() {
		first := ipLayer(ctx, "ipleak.net")
		second := ""
		if first != "" {
			second = ipLayer(ctx, "fallback-"+strings.ToLower(first)+".ipleak.net")
		}
		answers <- func(r *checkReport) { r.Preferred, r.Alternate = first, second }
	}()
	go func() {
		servers, seen := checkDNS(ctx)
		answers <- func(r *checkReport) { r.DNS, r.Seen = servers, seen }
	}()
	go func() {
		a := configuredResolver(ctx, dns)
		answers <- func(r *checkReport) { r.Configured = a }
	}()
	for _, family := range []string{"4", "6"} {
		go func() {
			v := enrichCheckIP(ctx, checkSTUN(ctx, family))
			answers <- func(r *checkReport) {
				if v != nil {
					r.RTC = append(append([]checkAddress{}, r.RTC...), *v)
				}
			}
		}()
	}
	var report checkReport
	for range 7 {
		select {
		case apply := <-answers:
			apply(&report)
			report.Progress++
			emit(report)
		case <-ctx.Done():
			report.Done, report.Error = true, true
			emit(report)
			return
		}
	}
	if report.V4 == nil && report.V6 == nil {
		report.Fallback = checkGeo(ctx, "https://api.ip.sb/geoip")
	}
	report.Done = true
	emit(report)
}

// Both DNS tests use fresh names and the OS resolver. The HTTP leg also
// exercises remote name resolution for a VPN returning synthetic addresses.
func dnsLook(ctx context.Context, host string) {
	sub, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	_, _ = net.DefaultResolver.LookupIPAddr(sub, host)
}

var bashID = regexp.MustCompile("^[0-9a-f]{8,64}$")

func bashCheck(ctx context.Context) (servers, seen []checkAddress) {
	id := strings.TrimSpace(string(checkFetch(ctx, "https://bash.ws/id")))
	if !bashID.MatchString(id) {
		return
	}
	salt := rand.Text()[:6]
	var wg sync.WaitGroup
	for i := range 6 {
		name := salt + strconv.Itoa(i) + "." + id + ".bash.ws"
		wg.Go(func() { dnsLook(ctx, name) })
		wg.Go(func() {
			sub, cancel := context.WithTimeout(ctx, 8*time.Second)
			defer cancel()
			checkFetch(sub, "http://h"+name+"/")
		})
	}
	wg.Wait()
	var list []json.RawMessage
	if json.Unmarshal(checkFetch(ctx, "https://bash.ws/dnsleak/test/"+id+"?json"), &list) != nil {
		return
	}
	for _, raw := range list {
		var entry struct{ Type string }
		if json.Unmarshal(raw, &entry) != nil {
			continue
		}
		if a := parseCheckGeo(raw); a != nil {
			if entry.Type == "dns" && len(servers) < 32 {
				servers = append(servers, *a)
			}
			if entry.Type == "ip" && len(seen) < 12 {
				seen = append(seen, *a)
			}
		}
	}
	return
}

func leakResolvers(ctx context.Context) []string {
	session := make([]byte, 20)
	if _, err := rand.Read(session); err != nil {
		return nil
	}
	prefix := hex.EncodeToString(session)
	var wg sync.WaitGroup
	var replies [6][]string
	for i := range 6 {
		wg.Go(func() {
			name := prefix + "-" + strconv.Itoa(i+1) + ".ipleak.net"
			dnsLook(ctx, name)
			var row struct{ IP map[string]json.RawMessage }
			if json.Unmarshal(checkFetch(ctx, "https://"+name+"/dnsdetection/"), &row) == nil {
				for key := range row.IP {
					if ip := validCheckIP(key); ip != "" {
						replies[i] = append(replies[i], ip)
					}
					if len(replies[i]) >= 32 {
						break
					}
				}
			}
		})
	}
	wg.Wait()
	var all []string
	for _, ips := range replies {
		all = append(all, ips...)
	}
	return all
}

func checkDNS(ctx context.Context) ([]checkAddress, []checkAddress) {
	var servers, seen []checkAddress
	var more []string
	var wg sync.WaitGroup
	wg.Go(func() { servers, seen = bashCheck(ctx) })
	wg.Go(func() { more = leakResolvers(ctx) })
	wg.Wait()
	known := map[string]bool{}
	var unique []checkAddress
	for _, s := range servers {
		if !known[s.IP] {
			known[s.IP] = true
			unique = append(unique, s)
		}
	}
	var extra []string
	for _, ip := range more {
		if !known[ip] {
			known[ip] = true
			extra = append(extra, ip)
		}
		if len(extra) == 16 {
			break
		}
	}
	entries := make([]*checkAddress, len(extra))
	for i, ip := range extra {
		wg.Go(func() { entries[i] = enrichCheckIP(ctx, ip) })
	}
	wg.Wait()
	for _, s := range entries {
		if s != nil {
			unique = append(unique, *s)
		}
	}
	return unique, seen
}

func checkSTUN(parent context.Context, family string) string {
	ctx, cancel := context.WithTimeout(parent, 9*time.Second)
	defer cancel()
	targets := []string{"stun.l.google.com:19302", "stun.cloudflare.com:3478"}
	if family == "6" {
		targets = append(targets, "[2001:4860:4864:5:8000::1]:19302", "[2606:4700:49::]:3478")
	}
	replies := make(chan string, len(targets))
	for _, addr := range targets {
		go func() { replies <- stunBind(ctx, "udp"+family, addr) }()
	}
	for range targets {
		select {
		case addr := <-replies:
			if addr != "" {
				return addr
			}
		case <-ctx.Done():
			return ""
		}
	}
	return ""
}
func stunBind(ctx context.Context, network, endpoint string) string {
	c, err := (&net.Dialer{Timeout: 4 * time.Second}).DialContext(ctx, network, endpoint)
	if err != nil {
		return ""
	}
	defer c.Close()
	stop := context.AfterFunc(ctx, func() { c.Close() })
	defer stop()
	msg, err := stun.Build(stun.TransactionID, stun.BindingRequest)
	if err != nil {
		return ""
	}
	buf := make([]byte, 2048)
	start := time.Now()
	for _, ms := range []int{500, 1500, 3500, 4000} {
		_ = c.SetDeadline(start.Add(time.Duration(ms) * time.Millisecond))
		if _, err = c.Write(msg.Raw); err != nil {
			return ""
		}
		for {
			n, err := c.Read(buf)
			if err != nil {
				break
			}
			var reply stun.Message
			if stun.Decode(buf[:n], &reply) != nil || reply.Type != stun.BindingSuccess || reply.TransactionID != msg.TransactionID {
				continue
			}
			var xor stun.XORMappedAddress
			if xor.GetFrom(&reply) == nil {
				return validCheckIP(xor.IP.String())
			}
			var plain stun.MappedAddress
			if plain.GetFrom(&reply) == nil {
				return validCheckIP(plain.IP.String())
			}
		}
	}
	return ""
}

var peerRE = regexp.MustCompile("href=['\"]/([0-9A-Fa-f:.]+)['\"]>[^<]*</a>\\s*,\\s*Port:\\s*<b>([0-9]+)</b>")

func parsePeers(body []byte) []checkAddress {
	seen := map[string]bool{}
	var peers []checkAddress
	for _, m := range peerRE.FindAllSubmatch(body, 64) {
		ip := validCheckIP(string(m[1]))
		port, err := strconv.ParseUint(string(m[2]), 10, 16)
		key := ip + "#" + string(m[2])
		if ip != "" && err == nil && port != 0 && !seen[key] {
			peers = append(peers, checkAddress{IP: ip, Port: int(port)})
			seen[key] = true
		}
	}
	return peers
}
