package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"regexp"
	"strings"
	"unicode"

	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/common/json/badoption"
	"github.com/sagernet/sing/service"
)

// Never put a user-entered secret or a certificate decision into the
// subscription body, export, logs, diagnosis payloads or HTTP authorization.
const vpnLoginPrefix = "#!hdy-local-vpn-v1 "

type vpnLogin struct {
	Key         string `json:"key"`
	Revision    string `json:"revision"`
	Username    string `json:"username"`
	Password    string `json:"password"`
	Fingerprint string `json:"fingerprint"`
}

type vpnHint struct {
	Key         string `json:"key"`
	Profile     string `json:"profile,omitempty"`
	Revision    string `json:"revision,omitempty"`
	Protocol    string `json:"protocol"`
	Name        string `json:"name,omitempty"`
	Missing     bool   `json:"missing,omitempty"`
	Changed     bool   `json:"changed,omitempty"`
	Fingerprint string `json:"fingerprint,omitempty"`
}

var peerDigest = regexp.MustCompile("^(?:[0-9A-F]{2}:){31}[0-9A-F]{2}$")
var ovpnAuthDirective = regexp.MustCompile(`(?im)^\s*auth-user-pass\b`)

// The upstream import check creates SSTP clients immediately and rejects
// an explicit password method before the user can supply their credentials.
// Use the same lazy construction as the runtime, only for these endpoints.
func deferSSTPLogin(content string) string {
	if !strings.HasPrefix(content, "{") || !strings.Contains(content, `"auth_methods"`) ||
		!strings.Contains(content, C.TypeSSTPClient) || !json.Valid([]byte(content)) {
		return content
	}
	var doc map[string]any
	decoder := json.NewDecoder(strings.NewReader(content))
	decoder.UseNumber()
	if decoder.Decode(&doc) != nil {
		return content
	}
	endpoints, _ := doc["endpoints"].([]any)
	changed := false
	for _, row := range endpoints {
		ep, _ := row.(map[string]any)
		if ep["type"] != C.TypeSSTPClient || ep["auth_methods"] == nil || ep["eap_tls"] != nil ||
			(ep["username"] != nil && ep["username"] != "") {
			continue
		}
		ep["lazy"] = true
		changed = true
	}
	if changed {
		if data, err := json.Marshal(doc); err == nil {
			return string(data)
		}
	}
	return content
}

func unpackLogins(content string) (string, map[string]vpnLogin, bool) {
	payload, ok := strings.CutPrefix(content, vpnLoginPrefix)
	if !ok {
		return content, nil, true
	}
	line, body, ok := strings.Cut(payload, "\n")
	var rows []vpnLogin
	if !ok || len(line) > 1<<20 || json.Unmarshal([]byte(line), &rows) != nil || len(rows) > maxNodes {
		return "", nil, false
	}
	byKey := make(map[string]vpnLogin, len(rows))
	for _, row := range rows {
		if len(row.Key) != 64 || len(row.Revision) != 64 || len(row.Username) > 1024 || len(row.Password) > 4096 ||
			strings.IndexFunc(row.Username+row.Password, unicode.IsControl) >= 0 ||
			(row.Fingerprint != "" && !peerDigest.MatchString(row.Fingerprint)) {
			return "", nil, false
		}
		byKey[row.Key] = row
	}
	return body, byKey, true
}

func vpnDigest(value any) string {
	data, _ := json.Marshal(value)
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

// Never apply a saved credential to an endpoint whose server list, TLS
// identity, trust roots, pins or provider-supplied login have changed.
func loginHint(n option.Outbound, ovpnAuth bool) vpnHint {
	var fields []any
	var user, password, sni string
	var missing bool
	server := vpnServer(n)
	switch opts := n.Options.(type) {
	case *option.OpenVPNClientEndpointOptions:
		fields = []any{n.Type, server, opts.Servers, opts.Network, opts.Mode, opts.StaticChallenge}
		user, password = opts.Username, opts.Password
		missing = opts.Mode != "static_key" && user == "" && ovpnAuth
		if opts.TLS != nil {
			sni = opts.TLS.ServerName
		}
	case *option.SSTPClientEndpointOptions:
		fields = []any{n.Type, server, opts.Host, opts.Identity, opts.AuthMethods, opts.EAPTLS}
		user, password = opts.Username, opts.Password
		missing = opts.EAPTLS == nil && user == ""
		if opts.TLS != nil {
			sni = opts.TLS.ServerName
		}
	default:
		return vpnHint{}
	}
	var tls any
	switch opts := n.Options.(type) {
	case *option.OpenVPNClientEndpointOptions:
		tls = opts.TLS
	case *option.SSTPClientEndpointOptions:
		tls = opts.TLS
	}
	name := server.Server
	if len(name) > 254 || strings.ContainsAny(name, "@/?#") || strings.IndexFunc(name, unicode.IsControl) >= 0 {
		name = ""
	}
	revision := vpnDigest([]any{user, password, tls})
	// One host can expose multiple accounts or trust policies. The IPC key
	// must identify the original endpoint, before applying local overrides.
	identity := vpnDigest(append(fields, sni, n.Tag, revision))
	return vpnHint{Key: identity, Revision: revision, Protocol: n.Type, Name: name, Missing: missing}
}

// Ask only for reachable endpoints. A filtered or invalid endpoint must
// not block a different node, but a hidden hop still needs its credentials.
func applyLogins(nodes []option.Outbound, content string, logins map[string]vpnLogin, hints *[]vpnHint) {
	auth := strings.HasPrefix(content, "{") || ovpnAuthDirective.MatchString(content)
	seen := make(map[*profileVertex]bool)
	var visit func(*profileVertex)
	visit = func(v *profileVertex) {
		if v == nil || seen[v] {
			return
		}
		seen[v] = true
		visit(v.via)
		visit(v.download)
		for _, member := range v.members {
			visit(member)
		}
		end := v.row
		if end.Type != C.TypeSSTPClient && end.Type != C.TypeOpenVPNClient {
			return
		}
		hint := loginHint(end, auth)
		if hint.Key == "" {
			return
		}
		v.login = &vpnHint{Key: hint.Key, Protocol: hint.Protocol}
		if row, ok := logins[hint.Key]; ok && row.Revision == hint.Revision {
			switch opts := end.Options.(type) {
			case *option.OpenVPNClientEndpointOptions:
				if row.Username != "" {
					opts.Username, opts.Password = row.Username, row.Password
					hint.Missing = false
				}
				if row.Fingerprint != "" {
					if opts.TLS == nil {
						opts.TLS = &option.OpenVPNOutboundTLSOptions{}
					}
					opts.TLS.PeerFingerprint = badoption.Listable[string]{strings.ToLower(strings.ReplaceAll(row.Fingerprint, ":", ""))}
					opts.TLS.Certificate = nil
				}
			case *option.SSTPClientEndpointOptions:
				if row.Username != "" {
					opts.Username, opts.Password = row.Username, row.Password
					hint.Missing = false
				}
				if row.Fingerprint != "" {
					if opts.TLS == nil {
						opts.TLS = &option.OutboundTLSOptions{}
					}
					hash, err := hex.DecodeString(strings.ReplaceAll(row.Fingerprint, ":", ""))
					if err == nil && len(hash) == sha256.Size {
						opts.TLS.Enabled = true
						opts.TLS.Insecure = false
						opts.TLS.CertificateSHA256 = badoption.Listable[[]byte]{hash}
						opts.TLS.Certificate = nil
					}
				}
			}
		}
		if hints != nil {
			*hints = append(*hints, hint)
		}
	}
	for _, n := range nodes {
		v, _ := n.Options.(*profileVertex)
		visit(v)
	}
}

func loginFailure(h vpnHint, err error) *vpnHint {
	if err == nil || h.Key == "" {
		return nil
	}
	text := err.Error()
	h.Name, h.Revision = "", ""
	h.Missing = false
	if _, rest, found := strings.Cut(text, "peer-fingerprint "); found && len(rest) >= 95 && peerDigest.MatchString(rest[:95]) &&
		(strings.Contains(text, "peer fingerprint mismatch") || strings.Contains(text, "certificate not trusted")) {
		h.Fingerprint = rest[:95]
		h.Changed = strings.Contains(text, "peer fingerprint mismatch")
		return &h
	}
	if strings.Contains(text, "authentication failed") && !strings.Contains(text, "authentication failed: temporary failure") && !strings.Contains(text, "authentication failed: dynamic challenge required") {
		h.Missing = true
		return &h
	}
	return nil
}

// StatusError is supplied by the actual OpenVPN/SSTP endpoint, including
// sing-box's lazy adapter. Do not expose its text or infer a failed login
// from a timeout, network failure or arbitrary remote body.
func vpnNeeds(ctx context.Context, ends []option.Endpoint, bindings map[string]vpnHint) []vpnHint {
	var needs []vpnHint
	manager := service.FromContext[adapter.OutboundManager](ctx)
	if manager == nil {
		return nil
	}
	for _, ep := range ends {
		binding, bound := bindings[ep.Tag]
		if !bound || binding.Protocol != ep.Type {
			continue
		}
		if out, ok := manager.Outbound(ep.Tag); ok {
			if err := adapter.StatusError(out); err != nil {
				if hint := loginFailure(binding, err); hint != nil {
					needs = append(needs, *hint)
					if len(needs) == 16 {
						break
					}
				}
			}
		}
	}
	return needs
}
