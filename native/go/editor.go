package main

import (
	"context"
	"encoding/json"
	"strings"

	"github.com/hiddify/hiddify-core/v2/confenc"
	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/sagernet/sing-box/experimental/libbox"
	"github.com/sagernet/sing-box/option"
	"gopkg.in/yaml.v3"
)

// The editor takes the original body from the UI's profile store. It never
// reads a live engine, saved VPN logins or provider credentials.
func editDocument(q request) status {
	r := emptyStatus(0)
	raw := strings.TrimSpace(q.Content)
	if raw == "" || strings.HasPrefix(raw, vpnLoginPrefix) || strings.HasPrefix(raw, filterPrefix) ||
		confenc.IsEnvelope([]byte(raw)) || strings.Contains(raw, `"_enc"`) ||
		strings.Contains(strings.ToLower(raw), "henc://") || strings.Contains(strings.ToLower(raw), "hiddify-enc:") {
		return r.withCode(badRequest)
	}
	if config.Protected(context.Background(), []byte(raw)) {
		return r.withCode(badRequest)
	}
	if q.ID == "yaml" {
		var doc map[string]any
		if yaml.Unmarshal([]byte(raw), &doc) != nil || doc["proxies"] == nil {
			return r.withCode(parseFailed)
		}
		data, err := json.Marshal(doc)
		if err != nil || len(data) > 8<<20 {
			return r.withCode(parseFailed)
		}
		r.Document = string(data)
		return r
	}
	ctx, cancel := context.WithCancel(libbox.BaseContext(nil))
	defer cancel()
	out := &option.Options{}
	if q.Query == "" {
		input, err := config.ParseConfig(ctx, &config.ReadOptions{Content: raw}, false, proxyOptions(), false)
		if err != nil || input == nil || len(input.Outbounds)+len(input.Endpoints) > maxNodes*2 {
			return r.withCode(parseFailed)
		}
		out.Outbounds, out.Endpoints = input.Outbounds, input.Endpoints
	} else {
		// Match the exact unique picker label. Traverse the pre-rename graph
		// so two nodes with the same display name cannot swap credentials.
		nodes, code := readProfile(raw, nil, nil)
		if code != ok {
			return r.withCode(code)
		}
		seen := make(map[*profileVertex]bool)
		var add func(*profileVertex)
		add = func(v *profileVertex) {
			if v == nil || seen[v] {
				return
			}
			seen[v] = true
			addProfileNode(out, v.row)
			add(v.via)
			add(v.download)
			for _, child := range v.members {
				add(child)
			}
		}
		for _, n := range nodes {
			if n.Tag == q.Query {
				if v, ok := n.Options.(*profileVertex); ok {
					add(v)
				} else {
					addProfileNode(out, n)
				}
				break
			}
		}
	}
	if len(out.Outbounds)+len(out.Endpoints) == 0 {
		return r.withCode(noNodes)
	}
	data, err := out.MarshalJSONContext(ctx)
	if err != nil || len(data) > 8<<20 {
		return r.withCode(parseFailed)
	}
	r.Document = string(data)
	return r
}
