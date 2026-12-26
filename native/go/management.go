package main

import (
	"bytes"
	"strings"
	"unicode/utf8"

	"github.com/hiddify/hiddify-core/v2/confenc"
	"github.com/sagernet/sing-box/hiddify/secret"
)

// Reveal only with the supplied provider password. Never fall back to an
// empty secret, a hardware identifier or the application's run-only path.
// An envelope additionally requires this build's matching app key.
func unlockProvider(data, password string) (string, bool) {
	if len(data) > 16<<20 || len(password) > 4096 || password == "" ||
		!utf8.ValidString(data) || !utf8.ValidString(password) || strings.ContainsRune(password, 0) {
		return "", false
	}
	content := []byte(strings.TrimSpace(strings.TrimPrefix(data, "\uFEFF")))
	var result []byte
	if confenc.IsEnvelope(content) {
		if !secret.EnvelopeNeedsPassword(string(content)) {
			return "", false
		}
		opened, index, err := confenc.OpenEnvelope(content, password)
		if err != nil || index != 0 {
			return "", false
		}
		result = opened
	} else {
		if !confenc.HasPasswordSlot(content) {
			return "", false
		}
		opened, err := confenc.Reveal(content, password)
		if err != nil || !opened.Revealable || opened.Protection == confenc.None {
			return "", false
		}
		result = opened.Content
	}
	if len(result) > 16<<20 || !utf8.Valid(result) || bytes.IndexByte(result, 0) >= 0 || len(bytes.TrimSpace(result)) == 0 {
		return "", false
	}
	return string(result), true
}
