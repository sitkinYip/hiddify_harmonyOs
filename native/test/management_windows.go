package main

import (
	"errors"
	"fmt"
	"strings"

	"github.com/hiddify/hiddify-core/v2/confenc"
	"github.com/hiddify/hiddify-core/v2/encodify"
)

func testUnlockProvider() error {
	// Synthetic publisher and app keys scoped to this loopback process.
	private, public, err := confenc.GenerateKeyPair()
	if err != nil {
		return err
	}
	restore := confenc.SetPrivateKeyForTest(private, public)
	defer restore()
	if err := testProfileSharing(public); err != nil {
		return err
	}
	const plain = `{"outbounds":[{"type":"socks","tag":"fixture","server":"hidden.invalid","server_port":1080}]}`
	const password = "provider-test-only"
	for _, text := range []string{"", plain, "henc://broken", "https://example.invalid/"} {
		if result, valid := unlockProvider(text, password); valid || result != "" {
			return errors.New("unprotected or malformed input accepted")
		}
	}
	for _, required := range []string{"", password} {
		opts := confenc.Options{Password: required}
		full, err := confenc.EncryptFull([]byte(plain), opts)
		if err != nil {
			return err
		}
		fields, err := confenc.EncryptFields([]byte(plain), opts)
		if err != nil {
			return err
		}
		envelope, err := confenc.EncryptEnvelope([]byte(plain), public, required)
		if err != nil {
			return err
		}
		for kind, encrypted := range map[string]string{"full": full, "fields": string(fields), "envelope": envelope} {
			for _, supplied := range []string{"", "incorrect", password} {
				result, valid := unlockProvider(encrypted, supplied)
				if valid != (required == password && supplied == password) ||
					valid && !strings.Contains(result, "hidden.invalid") || !valid && result != "" {
					return fmt.Errorf("%s password gate mismatch", kind)
				}
			}
		}
	}
	_, other, err := confenc.GenerateKeyPair()
	if err != nil {
		return err
	}
	foreign, err := confenc.EncryptEnvelope([]byte(plain), other, password)
	if err != nil {
		return err
	}
	if result, valid := unlockProvider(foreign, password); valid || result != "" {
		return errors.New("foreign app envelope accepted")
	}
	fmt.Fprintln(output, "Full, fields and envelope password authorization, absent slots and foreign app key rejection passed")
	return nil
}

func testProfileSharing(public string) error {
	const plain = `{"outbounds":[{"type":"socks","tag":"fixture","server":"hidden.invalid","server_port":1080}]}`
	if !verifyRecipient(public) {
		return errors.New("config recipient self-check failed")
	}
	// Android strips henc:// for a regular full-config share. Exercise
	// multiple independently sealed copies: some resemble an Encodify
	// password prompt. Every one must stay a protected, identical seal.
	for i := 0; i < 256; i++ {
		sealed, err := confenc.EncryptFull([]byte(plain), confenc.Options{PublicKey: public})
		if err != nil {
			return err
		}
		bare, ok := confenc.CutPrefix(sealed)
		reply := decodeShare(bare, shareOptions{})
		if !ok || reply.Kind != "full" || reply.Text != sealed {
			return fmt.Errorf("prefixless full share %d: unexpected %s", i, reply.Kind)
		}
	}
	lockedText, err := encodify.Encode([]byte(plain), encodify.Options{Method: "letters", Lang: "en", Secret: "fixture-open"})
	if err != nil || decodeShare(lockedText, shareOptions{}).Kind != "password" ||
		decodeShare(lockedText, shareOptions{Password: "fixture-bad"}).Kind != "wrong" {
		return errors.New("locked Encodify text lost its password challenge")
	}
	if reply := decodeShare(lockedText, shareOptions{Password: "fixture-open"}); reply.Kind != "decoded" || reply.Text != plain {
		return errors.New("locked Encodify text did not open with the provided password")
	}
	fmt.Fprintln(output, "256 prefixless full seals and Encodify password prompts passed")
	for _, method := range append([]string{""}, encodifyMethods...) {
		opt := shareOptions{Recipient: "device", Lang: "zh", Method: method, Mode: "full"}
		encoded := encodeShare(plain, opt)
		if encoded.Kind != "encoded" || strings.Contains(encoded.Text, "hidden.invalid") {
			return fmt.Errorf("could not encode %s", method)
		}
		decoded := decodeShare(encoded.Text, shareOptions{})
		if decoded.Kind != "full" || strings.Contains(decoded.Text, "hidden.invalid") {
			return fmt.Errorf("protected share method %q failed: %s", method, decoded.Kind)
		}
		opened, err := confenc.Open([]byte(decoded.Text), "")
		if err != nil || string(opened.Content) != plain {
			return fmt.Errorf("protected %s changed the content", method)
		}
	}
	for _, lang := range []string{"en", "zh", "fa", "ru"} {
		opt := shareOptions{Recipient: "device", Lang: lang, Method: "mini", Carrier: "A {} Z", Opening: "fixture-hwid", OpeningKind: "device"}
		encoded := encodeShare("https://subscription.invalid/path", opt)
		if encoded.Kind != "encoded" || decodeShare(encoded.Text, shareOptions{}).Kind != "password" ||
			decodeShare(encoded.Text, shareOptions{Password: "bad"}).Kind != "wrong" {
			return fmt.Errorf("opening restrictions failed for %s", lang)
		}
		decoded := decodeShare(encoded.Text, shareOptions{HWID: opt.Opening})
		if decoded.Kind != "link" || strings.Contains(decoded.Text, "subscription.invalid") {
			return fmt.Errorf("encrypted subscription leaked for %s", lang)
		}
	}
	locked := encodeShare(plain, shareOptions{Mode: "fields", Password: "reveal-test", Recipient: "device"})
	if locked.Kind != "encoded" || strings.Contains(locked.Text, "hidden.invalid") {
		return errors.New("field encryption failed")
	}
	restricted := profileProtection(request{Op: "profileSeal", Content: locked.Text})
	if restricted.Share.Kind != "fields" || !restricted.Share.Unlockable || restricted.Share.Text != locked.Text {
		return errors.New("ciphertext-only share failed")
	}
	if got := profileProtection(request{Op: "profileSeal", Content: plain}); got.Share.Text != "" {
		return errors.New("plaintext shared from protected profile")
	}
	if got := decodeShare("c3M6Ly9leGFtcGxlLmludmFsaWQ6MTA4MCNGaXh0dXJlCg==", shareOptions{}); got.Kind != "plain" {
		return errors.New("ordinary subscription misclassified")
	}
	fmt.Fprintln(output, "Config key self-check, seven Encodify formats, device and password restrictions, encrypted links and ciphertext-only sharing passed")
	return nil
}
