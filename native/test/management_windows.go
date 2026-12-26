package main

import (
	"errors"
	"fmt"
	"strings"

	"github.com/hiddify/hiddify-core/v2/confenc"
)

func testUnlockProvider() error {
	// Synthetic publisher and app keys scoped to this loopback process.
	private, public, err := confenc.GenerateKeyPair()
	if err != nil {
		return err
	}
	restore := confenc.SetPrivateKeyForTest(private, public)
	defer restore()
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
