package main

import (
	"bytes"
	"regexp"
	"testing"
)

func TestSeedFormat(t *testing.T) {
	pattern := regexp.MustCompile("^[A-Za-z0-9]{24}$")
	seen := make(map[string]bool)
	for range 16 {
		seed := newSeed()
		if !pattern.MatchString(seed) || seen[seed] {
			t.Fatal("expected distinct 24-character alphanumeric installation IDs")
		}
		seen[seed] = true
	}
}

func TestHostID(t *testing.T) {
	// Fixed synthetic vectors independently computed with .NET HMACSHA256.
	// The ArkTS caller passes only the normalized hostname, never the URL.
	for host, want := range map[string]string{
		"host.example.org":  "9fe59408752723258c8a73de70694a30",
		"other.example.org": "177f42c2cf411897afbb0291c529a5aa",
	} {
		for range 2 {
			seed := []byte("ABcd1234EFgh5678IJkl9012")
			if hostID(seed, host) != want {
				t.Fatalf("unexpected host ID for %s", host)
			}
			if !bytes.Equal(seed, make([]byte, len(seed))) {
				t.Fatal("host ID did not clear the transient seed buffer")
			}
		}
	}
}

func TestProbeHash(t *testing.T) {
	// SHA-256 of the exact UTF-8 bytes, standard Base64 including padding.
	for text, want := range map[string]string{
		"":                               "47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=",
		"abc":                            "ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0=",
		"配置检查\nhttps://example.invalid/": "gtArridSr4LnBBDQDaGDm7uXfVb1tS13kNiNAhcS3QY=",
	} {
		if probeHash(text) != want {
			t.Fatal("probe hash encoding mismatch")
		}
	}
}
