package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"strings"
	"sync/atomic"
	"unicode/utf8"

	"github.com/hiddify/hiddify-core/v2/confenc"
	"github.com/hiddify/hiddify-core/v2/encodify"
	"github.com/sagernet/sing-box/hiddify/secret"
)

// The device implementation obtains a public key from HUKS. Loopback uses
// only the ephemeral key pair installed by the upstream test helper.
var configRecipient = func(create bool) string {
	if confenc.CanOpen() {
		return confenc.PublicKey()
	}
	return ""
}

type shareOptions struct {
	Mode, Password, Opening, Recipient, OpeningKind string
	Method, Lang, Carrier, HWID                     string
}

type shareReply struct {
	Issue      *receiverIssue `json:"issue,omitempty"`
	Kind       string         `json:"kind"`
	Text       string         `json:"text,omitempty"`
	Unlockable bool           `json:"unlockable,omitempty"`
	Lengths    map[string]int `json:"lengths,omitempty"`
}

// Only the stage and public SDK return code are diagnostic data. Never
// serialize native error strings, aliases, key material or payload bytes.
type receiverIssue struct {
	Stage int `json:"stage"`
	Code  int `json:"code"`
}

var lastReceiverIssue atomic.Pointer[receiverIssue]

func recordReceiverIssue(stage, code int) {
	lastReceiverIssue.Store(&receiverIssue{Stage: stage, Code: code})
}

func shareError(kind string) *shareReply { return &shareReply{Kind: kind} }

func shareText(kind, text string) *shareReply {
	if len(text) > 8<<20 {
		return shareError("large")
	}
	if strings.TrimSpace(text) == "" || !utf8.ValidString(text) || strings.ContainsRune(text, 0) {
		return shareError("invalid")
	}
	return &shareReply{Kind: kind, Text: text}
}

func profileProtection(q request) status {
	r := emptyStatus(0)
	var opt shareOptions
	if len(q.Settings) > 32768 || (q.Settings != "" && json.Unmarshal([]byte(q.Settings), &opt) != nil) ||
		len(opt.Password) > 4096 || len(opt.Opening) > 4096 || len(opt.HWID) > 512 ||
		len(opt.Carrier) > 16384 || strings.ContainsRune(q.Content, 0) {
		return r.withCode(badRequest)
	}
	switch q.Op {
	case "profileKey":
		// Confirm the non-exportable key is actually usable before offering
		// it to a provider. No user profile, link or network is involved.
		lastReceiverIssue.Store(nil)
		public := configRecipient(true)
		r.Share = shareError("key")
		if public != "" && verifyRecipient(public) {
			r.Share = shareText("public", public)
		} else {
			r.Share.Issue = lastReceiverIssue.Load()
			if r.Share.Issue == nil {
				r.Share.Issue = &receiverIssue{Stage: 13}
			}
		}
	case "profileEncode":
		r.Share = encodeShare(q.Content, opt)
	case "profileDecode":
		r.Share = decodeShare(strings.TrimSpace(q.Content), opt)
	case "profileSeal":
		// Explicit allow-list for sharing an existing encrypted document.
		// Never return a decoded config, a provider URL or an auth header.
		r.Share = shareError("invalid")
		body := []byte(q.Content)
		if mode := confenc.Detect(body); mode != confenc.None {
			if _, err := confenc.Open(body, ""); err == nil {
				r.Share = shareText("full", q.Content)
				if mode == confenc.Fields {
					r.Share.Kind = "fields"
				}
				r.Share.Unlockable = confenc.HasPasswordSlot(body)
			}
		}
	}
	return r
}

func verifyRecipient(public string) bool {
	const sample = `{"outbounds":[{"type":"socks","server":"fixture.invalid","server_port":1080}]}`
	for _, mode := range []string{"full", "fields"} {
		encoded := encodeShare(sample, shareOptions{Mode: mode, Recipient: public, Method: "letters", Lang: "zh",
			OpeningKind: "password", Opening: "self-check"})
		if encoded.Kind != "encoded" {
			return false
		}
		decoded := decodeShare(encoded.Text, shareOptions{Password: "self-check"})
		if decoded.Kind != mode {
			return false
		}
		opened, err := confenc.Open([]byte(decoded.Text), "")
		if err != nil || !bytes.Equal(opened.Content, []byte(sample)) {
			return false
		}
	}
	return true
}

var encodifyMethods = []string{"letters", "mini", "compact", "sentence", "stealth", "zwc", "compressed"}

// Follow the release's three stages: config lock, opening restriction,
// then Encodify. A selected method can never fall back to plain output.
func encodeShare(source string, opt shareOptions) *shareReply {
	if source == "" || len(source) > 8<<20 ||
		(opt.OpeningKind != "" && opt.OpeningKind != "password" && opt.OpeningKind != "device") ||
		(opt.OpeningKind == "") != (opt.Opening == "") ||
		(opt.Mode == "" && opt.Password != "") {
		return shareError("invalid")
	}
	public := opt.Recipient
	switch public {
	case "device":
		public = configRecipient(true)
	case "official":
		public = confenc.PublicKey()
	}
	if raw, err := secret.DecodeB64(public); err != nil || len(raw) != 32 {
		return shareError("key")
	}
	data := []byte(source)
	if confenc.Detect(data) != confenc.None && opt.Mode != "" {
		return shareError("invalid")
	}
	locked := source
	var err error
	options := confenc.Options{PublicKey: public, Password: opt.Password}
	switch opt.Mode {
	case "full":
		locked, err = confenc.EncryptFull(data, options)
	case "fields":
		if !json.Valid(data) {
			return shareError("invalid")
		}
		var fields []byte
		fields, err = confenc.EncryptFields(encodify.CompactJSON(data), options)
		locked = string(fields)
	case "":
	default:
		return shareError("invalid")
	}
	if err != nil {
		return shareError("invalid")
	}
	bare, sealed := confenc.CutPrefix(locked)
	normal := bare
	if !sealed {
		normal = locked
	}
	if !sealed || opt.Opening != "" {
		outer, err := confenc.EncryptEnvelope([]byte(locked), public, opt.Opening)
		if err != nil {
			return shareError("invalid")
		}
		bare, _ = confenc.CutPrefix(outer)
		if opt.Opening != "" {
			normal = bare
		}
	}
	lengths := map[string]int{"plain": utf8.RuneCountInString(normal)}
	selected := ""
	if opt.Method == "" {
		selected = normal
	}
	for _, method := range encodifyMethods {
		if len(bare) > 16<<10 && method != opt.Method {
			continue
		}
		// Bound expansion before building a long carrier or sentence.
		factor := map[string]int{"letters": 6, "compact": 6, "mini": 8, "sentence": 48, "stealth": 96, "zwc": 24, "compressed": 2}[method]
		if len(bare) > (8<<20)/factor {
			if opt.Method == method {
				return shareError("large")
			}
			continue
		}
		spec := encodify.Options{Method: encodify.Method(method), Lang: encodify.Lang(opt.Lang)}
		if method == opt.Method {
			spec.Carrier = opt.Carrier
		}
		text, err := encodify.Encode([]byte(bare), spec)
		if err == nil {
			lengths[method] = utf8.RuneCountInString(text)
			if method == opt.Method {
				selected = text
			}
		}
	}
	reply := shareText("encoded", selected)
	reply.Lengths = lengths
	return reply
}

func challenge(password string) *shareReply {
	if password == "" {
		return shareError("password")
	}
	return shareError("wrong")
}

func deviceLink(plain []byte) *shareReply {
	public := configRecipient(true)
	if public == "" {
		return shareError("key")
	}
	encrypted, err := confenc.EncryptFull(plain, confenc.Options{PublicKey: public})
	if err != nil {
		return shareError("invalid")
	}
	return shareText("link", encrypted)
}

func decodeShare(text string, opt shareOptions) *shareReply {
	data := []byte(text)
	changed := false
	needsSecret := false
	if !confenc.IsEnvelope(data) && confenc.Detect(data) == confenc.None &&
		(encodify.IsCompressedText(text) || !strings.Contains(text, "://")) {
		res, err := encodify.Decode(text, opt.HWID, opt.Password)
		if err == nil {
			data = bytes.TrimSpace(res.Content)
			changed = true
		} else if errors.Is(err, encodify.ErrNeedSecret) {
			// A prefixless full seal can also resemble a locked Encodify
			// message. Defer that hint until confenc authenticates the seal.
			needsSecret = true
		}
	}
	if confenc.IsEnvelope(data) {
		opened, _, err := confenc.OpenEnvelope(data, opt.HWID, opt.Password)
		if errors.Is(err, confenc.ErrNeedOpeningPassword) {
			return challenge(opt.Password)
		}
		if err != nil {
			return shareError("foreign")
		}
		if confenc.IsSubscriptionLink(opened) {
			return deviceLink(opened)
		}
		data, changed = opened, true
	}
	if len(data) > 8<<20 {
		return shareError("large")
	}
	mode := confenc.Detect(data)
	if mode == confenc.None && len(data) >= 66 && bytes.IndexAny(data, " \n:/.{") < 0 {
		// Android shares a full seal without the henc:// marker. Only
		// restore it on successful authentication or a provider password slot.
		candidate := []byte(confenc.FullPrefix + string(data))
		// An ordinary base64 subscription of links must not be treated as
		// a password challenge. Only a v2 binary header can be bare here.
		if raw, err := secret.DecodeB64(string(data[:4])); err == nil && len(raw) == 3 && raw[0]>>4 == 2 {
			data, mode = candidate, confenc.Full
		}
	}
	if mode != confenc.None {
		opened, err := confenc.Open(data, "")
		if err != nil {
			if !confenc.HasPasswordSlot(data) {
				if needsSecret {
					return challenge(opt.Password)
				}
				return shareError("foreign")
			}
			plain, authorized := unlockProvider(string(data), opt.Password)
			if !authorized {
				return challenge(opt.Password)
			}
			if confenc.IsSubscriptionLink([]byte(plain)) {
				return deviceLink([]byte(plain))
			}
			return shareText("decoded", plain)
		}
		if mode == confenc.Full && confenc.IsSubscriptionLink(opened.Content) {
			return shareText("link", string(data))
		}
		if mode == confenc.Fields {
			return shareText("fields", string(data))
		}
		return shareText("full", string(data))
	}
	if needsSecret {
		return challenge(opt.Password)
	}
	if changed {
		return shareText("decoded", string(data))
	}
	return shareError("plain")
}
