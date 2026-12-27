package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"slices"
	"strconv"
	"strings"
	"sync/atomic"
	"unicode"
	"unicode/utf8"

	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/hiddify/ray2sing/ray2sing"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/experimental/libbox"
	boxlog "github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	"github.com/xmdhs/clash2singbox/convert"
)

// Hiddify 6.2.1 normally expands nested subscriptions via http.DefaultClient.
// This private Go runtime consumes the body fetched by ArkTS, never a URL.
// The proxy engine has its own dialers and its own DNS transport.
type noFetch struct{}
type nestedCounterKey struct{}

func (noFetch) RoundTrip(req *http.Request) (*http.Response, error) {
	// The core expands nested subscriptions concurrently and silently drops a
	// failed fetch before WithSkippedLinks sees it. Count only this parse's
	// attempts, without retaining or forwarding any URL.
	if n, ok := req.Context().Value(nestedCounterKey{}).(*atomic.Int32); ok {
		n.Add(1)
	}
	return nil, errors.ErrUnsupported
}

func init() {
	http.DefaultClient = &http.Client{Transport: noFetch{}}
	// Some upstream converters use fmt.Printf independently of the box logger.
	// Replace only the Go variables, not the host application's descriptors.
	sink, _ := os.OpenFile(os.DevNull, os.O_WRONLY, 0)
	os.Stdout, os.Stderr = sink, sink
	log.SetOutput(io.Discard)
	boxlog.SetStdLogger(boxlog.NewNOPFactory().Logger())
}

func proxyOptions() *config.HiddifyOptions {
	h := config.DefaultHiddifyOptions()
	h.EnableNTP = false
	h.EnableClashApi = false
	h.LogFile = ""
	h.EnableTun = false
	h.AutoRedirect = false
	h.MixedPort = 0
	h.UseSystemTLSEngine = new(bool)
	// With no list Hiddify tries to resolve the default check hostname via
	// the system resolver while building the profile. This application only
	// tests through explicit outbounds after the service has started.
	h.ConnectionTestUrl = defaultProbeURL
	h.ConnectionTestUrls = []string{defaultProbeURL}
	return h
}

// Only ProfileStore can prepend this line. Do not merge arbitrary client or
// provider options into the parser's HiddifyOptions.
const filterPrefix = "#!hdy-local-profile-filter-v1 "

func localFilter(line string) *config.HiddifyOptions {
	if len(line) > 64<<10 || !utf8.ValidString(line) || strings.ContainsRune(line, '\r') {
		return nil
	}
	d := json.NewDecoder(strings.NewReader(line))
	if start, err := d.Token(); err != nil || start != json.Delim('{') {
		return nil
	}
	h := &config.HiddifyOptions{}
	seen := make(map[string]bool)
	for d.More() {
		token, err := d.Token()
		key, valid := token.(string)
		if err != nil || !valid || seen[key] {
			return nil
		}
		seen[key] = true
		var list *[]string
		switch key {
		case "keepNames":
			list = &h.KeepNames
		case "dropNames":
			list = &h.DropNames
		case "keepProtocols":
			list = &h.KeepProtocols
		case "dropProtocols":
			list = &h.DropProtocols
		case "keepCountries":
			list = &h.KeepCountries
		case "dropCountries":
			list = &h.DropCountries
		case "dropDuplicates", "dropInsecure":
			value, err := d.Token()
			b, valid := value.(bool)
			if err != nil || !valid {
				return nil
			}
			if key == "dropDuplicates" {
				h.DropDuplicates = b
			} else {
				h.DropInsecure = b
			}
			continue
		default:
			return nil
		}
		if d.Decode(list) != nil || *list == nil || !validFilterValues(key, *list) {
			return nil
		}
	}
	if end, err := d.Token(); err != nil || end != json.Delim('}') {
		return nil
	}
	if _, err := d.Token(); err != io.EOF {
		return nil
	}
	return h
}

func validFilterValues(key string, values []string) bool {
	countries := strings.HasSuffix(key, "Countries")
	if len(values) > 676 || (!countries && len(values) > 32) {
		return false
	}
	for _, v := range values {
		if strings.TrimSpace(v) == "" || len(v) > 512 || strings.IndexFunc(v, unicode.IsControl) >= 0 {
			return false
		}
		if countries && (len(v) != 2 || v[0] < 'A' || v[0] > 'Z' || v[1] < 'A' || v[1] > 'Z') {
			return false
		}
		if strings.HasSuffix(key, "Protocols") && (len(v) > 32 || strings.IndexFunc(v, func(r rune) bool {
			return r <= ' ' || r > '~'
		}) >= 0) {
			return false
		}
	}
	return true
}

func parseNodes(content string) ([]option.Outbound, int) {
	return parsePreferred(content, nil)
}

func parsePreferred(content string, preferred *string) ([]option.Outbound, int) {
	return readProfile(content, preferred, nil)
}

// Count each rejected entry only once. The UI gets the accepted count from
// len(nodes). Neither parser errors nor input-supplied protocol names cross
// the bridge, even for an all-invalid document.
type importReport struct {
	Invalid     int    `json:"invalid"`
	Unsupported int    `json:"unsupported"`
	Dependent   int    `json:"dependent"`
	Filtered    int    `json:"filtered"`
	Reason      string `json:"reason,omitempty"`
}

func (r *importReport) recordLinks(skipped *ray2sing.SkippedLinks, nested int, err error) {
	// WithSkippedLinks reports the count and only the FIRST reason. Do not
	// attribute that one reason to all the other unreadable links.
	if skipped.Count > 0 {
		r.Invalid += skipped.Count
		switch {
		case strings.HasPrefix(skipped.FirstReason, "not supported: ") && skipped.FirstReason != "not supported: text":
			r.Reason = "unsupportedScheme"
			r.Invalid--
			r.Unsupported++
		case strings.Contains(skipped.FirstReason, "unknown transport type"):
			r.Reason = "transport"
		case strings.Contains(skipped.FirstReason, "parse host key"):
			r.Reason = "hostKey"
		default:
			r.Reason = "invalidLink"
		}
	}
	if nested > 0 {
		r.Unsupported += nested
		if r.Reason == "" {
			r.Reason = "nested"
		}
	}
	if err == nil {
		return
	}
	var rejected *ray2sing.NoOutboundsError
	switch {
	case errors.As(err, &rejected):
		// If no link could be read the core reports individual parser
		// failures instead. A broken chain still represents only one line.
		bad := min(rejected.Lines, rejected.Failed+rejected.Unsupported[ray2sing.TextLine])
		unknown := 0
		for scheme, count := range rejected.Unsupported {
			if scheme != ray2sing.TextLine {
				unknown += count
			}
		}
		r.Invalid += bad
		r.Unsupported += min(rejected.Lines-bad, unknown)
		switch {
		case strings.Contains(rejected.FirstError, "unknown transport type"):
			r.Reason = "transport"
		case strings.Contains(rejected.FirstError, "parse host key"):
			r.Reason = "hostKey"
		case bad > 0:
			r.Reason = "invalidLink"
		case unknown > 0:
			r.Reason = "unsupportedScheme"
		}
	case strings.Contains(err.Error(), "parse host key"):
		r.Reason = "hostKey"
	case errors.Is(err, config.ErrHTMLContent):
		r.Reason = "html"
	case errors.Is(err, convert.ErrNotSupportType), strings.Contains(err.Error(), "unknown outbound type: "),
		strings.Contains(err.Error(), "unknown endpoint type: "):
		// A rejected structured document may name only the first broken
		// entry. Never invent a count for entries we did not receive.
		r.Reason = "unsupportedScheme"
	case strings.Contains(err.Error(), "dependency[") || strings.Contains(err.Error(), "circular outbound dependency"):
		r.Reason = "dependency"
	}
}

func readProfile(content string, preferred *string, report *importReport) ([]option.Outbound, int) {
	return readLogins(content, preferred, report, nil)
}
func readLogins(content string, preferred *string, report *importReport, hints *[]vpnHint) ([]option.Outbound, int) {
	if len(content) > 16<<20 {
		return nil, tooLarge
	}
	content, logins, valid := unpackLogins(content)
	if !valid {
		return nil, parseFailed
	}
	var filter *config.HiddifyOptions
	if payload, framed := strings.CutPrefix(content, filterPrefix); framed {
		line, body, found := strings.Cut(payload, "\n")
		if !found || strings.HasPrefix(strings.TrimLeftFunc(body, func(r rune) bool {
			return unicode.IsSpace(r) || r == '\uFEFF'
		}), filterPrefix) {
			return nil, parseFailed
		}
		filter = localFilter(line)
		if filter == nil {
			return nil, parseFailed
		}
		content = body
	}
	content = strings.TrimSpace(strings.TrimPrefix(content, "\uFEFF"))
	if content == "" || !utf8.ValidString(content) {
		return nil, parseFailed
	}
	ctx, cancel := context.WithCancel(libbox.BaseContext(nil))
	defer cancel()
	var skipped *ray2sing.SkippedLinks
	var nested atomic.Int32
	if report != nil {
		ctx, skipped = config.WithSkippedLinks(ctx)
		ctx = context.WithValue(ctx, nestedCounterKey{}, &nested)
	}
	// Sing-box also exports a single endpoint object. Wrap only a document
	// explicitly typed as a client endpoint, preserving every field verbatim.
	if strings.HasPrefix(content, "{") && (strings.Contains(content, C.TypeOpenVPNClient) ||
		strings.Contains(content, C.TypeSSTPClient) || strings.Contains(content, C.TypeWireGuard) || strings.Contains(content, C.TypeAwg)) {
		var single struct {
			Type string `json:"type"`
		}
		if json.Unmarshal([]byte(content), &single) == nil && isEndpoint(option.Outbound{Type: single.Type}) {
			content = `{"endpoints":[` + content + `]}`
		}
	}
	cfg, err := config.ParseConfig(ctx, &config.ReadOptions{Content: deferSSTPLogin(content)}, false, proxyOptions(), false)
	if report != nil {
		report.recordLinks(skipped, int(nested.Load()), err)
		if err != nil && strings.HasPrefix(content, "ssh://") && !strings.Contains(content, "hk=") {
			report.Reason = "hostKey"
		}
	}
	if err != nil || cfg == nil {
		return nil, parseFailed
	}
	if len(cfg.Outbounds)+len(cfg.Endpoints) > maxNodes*2 {
		return nil, tooLarge
	}
	var result []option.Outbound
	names := make(map[string]bool)
	for i, vertex := range vpnGraph(cfg) {
		node := vertex.row
		name := strings.TrimSpace(node.Tag)
		if strings.Contains(name, "\u00a7hide\u00a7") {
			continue
		}
		if issue := vertex.issue; issue != usableNode {
			if report != nil {
				switch issue {
				case malformedNode:
					report.Invalid++
					if opts, valid := node.Options.(*option.SSHOutboundOptions); valid && len(opts.HostKey) == 0 && report.Reason == "" {
						report.Reason = "hostKey"
					}
				case unsupportedNode:
					report.Unsupported++
				case dependentNode:
					report.Dependent++
				}
			}
			continue
		}
		// ray2sing appends the source index for internal deduplication.
		const suffix = " \u00a7 "
		if sep := strings.LastIndex(name, suffix); sep >= 0 {
			if _, err := strconv.ParseUint(name[sep+len(suffix):], 10, 64); err == nil {
				name = name[:sep]
			}
		}
		const marker = "§default§"
		isDefault := strings.Contains(name, marker)
		name = strings.TrimSpace(strings.ReplaceAll(name, marker, ""))
		if name == "" || name == autoTag || len(name) > 512 || strings.Contains(name, "://") ||
			strings.Contains(name, "@") || strings.IndexFunc(name, unicode.IsControl) >= 0 {
			name = fmt.Sprintf("%s %d", node.Type, i+1)
		}
		root := name
		for n := 2; names[name]; n++ {
			name = fmt.Sprintf("%s (%d)", root, n)
		}
		names[name] = true
		if preferred != nil && isDefault && *preferred == "" {
			*preferred = name
		}
		node.Tag = name
		result = append(result, node)
		if len(result) > maxNodes {
			return nil, tooLarge
		}
	}
	// Keep the original order and the final, unique labels. A nil set means
	// no rules. An empty set must never fall back to using excluded proxies.
	if filter != nil {
		flat := &option.Options{}
		for _, n := range result {
			addProfileNode(flat, plainNode(n))
		}
		keep := config.FilteredProxies(ctx, flat, filter)
		if keep != nil {
			before := len(result)
			result = slices.DeleteFunc(result, func(n option.Outbound) bool { return !keep[n.Tag] })
			if report != nil {
				report.Filtered = before - len(result)
			}
		}
	}
	if len(result) == 0 {
		return nil, noNodes
	}
	if len(cfg.Endpoints) > 0 {
		applyLogins(result, content, logins, hints)
	}
	return result, ok
}

func supportedDetour(node option.Outbound, detour string) bool {
	return classifyOutbound(node, detour) == usableNode
}

type nodeStatus uint8

const (
	usableNode nodeStatus = iota
	helperNode
	malformedNode
	unsupportedNode
	dependentNode
)

// Groups, plain direct routes, and other built-in helpers were never
// selectable proxy nodes. A masked direct is a serverless profile, though.
func classifyOutbound(node option.Outbound, detour string) nodeStatus {
	kind := node.Type
	if invalid, ok := node.Options.(*option.HInvalidOptions); ok {
		kind = invalid.OriginalType
	}
	switch kind {
	case C.TypeOpenVPNClient, C.TypeSSTPClient, C.TypeWireGuard, C.TypeAwg:
		if issue := endpointIssue(node); issue != usableNode {
			return issue
		}
	case C.TypeSSH:
		opts, valid := node.Options.(*option.SSHOutboundOptions)
		if !valid || opts.PrivateKeyPath != "" {
			return unsupportedNode
		}
		if opts.ServerPort == 0 || len(opts.HostKey) == 0 || (opts.Password == "" && len(opts.PrivateKey) == 0) {
			return malformedNode
		}
		for _, key := range opts.HostKey {
			if strings.TrimSpace(key) == "" {
				return malformedNode
			}
		}
	case C.TypeShadowTLS:
		opts, valid := node.Options.(*option.ShadowTLSOutboundOptions)
		if !valid || opts.ServerPort == 0 || opts.TLS == nil || !opts.TLS.Enabled || opts.Version < 0 || opts.Version > 3 ||
			(opts.Version >= 2 && opts.Password == "") {
			return malformedNode
		}
	case C.TypeJuicity:
		opts, valid := node.Options.(*option.JuicityOutboundOptions)
		if !valid || opts.ServerPort == 0 || opts.UUID == "" || opts.Password == "" {
			return malformedNode
		}
	case C.TypeTrustTunnel:
		opts, valid := node.Options.(*option.TrustTunnelOutboundOptions)
		if !valid || opts.ServerPort == 0 || opts.Username == "" || opts.Password == "" || opts.TLS == nil || !opts.TLS.Enabled {
			return malformedNode
		}
	case C.TypeMieru:
		opts, valid := node.Options.(*option.MieruOutboundOptions)
		if !valid || opts.UserName == "" || opts.Password == "" || len(opts.PortBindings) == 0 ||
			(opts.ServerPort != 0 && (len(opts.PortBindings) != 1 || opts.PortBindings[0].Port != opts.ServerPort)) {
			return malformedNode
		}
		for _, binding := range opts.PortBindings {
			if (!strings.EqualFold(binding.Protocol, "TCP") && !strings.EqualFold(binding.Protocol, "UDP")) ||
				(binding.Port == 0) == (binding.PortRange == "") {
				return malformedNode
			}
		}
	case C.TypeSOCKS, C.TypeHTTP, C.TypeShadowsocks, C.TypeTrojan, C.TypeVLESS, C.TypeVMess,
		C.TypeHysteria, C.TypeHysteria2, C.TypeTUIC, C.TypeAnyTLS, C.TypeSnell:
	case C.TypeSelector, C.TypeURLTest, C.TypeBalancer, C.TypeFallback, C.TypeBlock, C.TypeDNS, C.TypeBridge:
		return helperNode
	case C.TypeDirect:
		opts, valid := node.Options.(*option.DirectOutboundOptions)
		if !valid || (!opts.TLSFragment.Enabled && opts.FinalMask.IsEmpty()) {
			return helperNode
		}
		if opts.Detour != "" || detour != "" {
			return unsupportedNode
		}
	case "", C.TypeHInvalidConfig:
		return malformedNode
	default:
		return unsupportedNode
	}
	server, ok := node.Options.(option.ServerOptionsWrapper)
	if kind != C.TypeDirect && !isEndpoint(node) && (!ok || strings.TrimSpace(server.TakeServerOptions().Server) == "") {
		return malformedNode
	}
	if dialer, ok := node.Options.(option.DialerOptionsWrapper); ok {
		d := dialer.TakeDialerOptions()
		if d.Detour != detour {
			return dependentNode
		}
		if d.ProtectPath != "" || d.NetNs != "" {
			return unsupportedNode
		}
	}
	if tls, ok := node.Options.(option.OutboundTLSOptionsWrapper); ok {
		if opts := tls.TakeOutboundTLSOptions(); opts != nil &&
			(opts.CertificatePath != "" || opts.ClientCertificatePath != "" || opts.ClientKeyPath != "" || opts.ECH != nil && opts.ECH.ConfigPath != "") {
			return unsupportedNode
		}
	}
	return usableNode
}
