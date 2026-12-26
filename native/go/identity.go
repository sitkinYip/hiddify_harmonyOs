package main

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"math/big"
)

// Android's 24-character installation identifier, generated only on opt-in.
func newSeed() string {
	const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
	var seed [24]byte
	for i := range seed {
		n, err := rand.Int(rand.Reader, big.NewInt(int64(len(alphabet))))
		if err != nil {
			return ""
		}
		seed[i] = alphabet[n.Int64()]
	}
	return string(seed[:])
}

func hostID(seed []byte, host string) string {
	defer clear(seed)
	h := hmac.New(sha256.New, seed)
	h.Write([]byte(host))
	return hex.EncodeToString(h.Sum(nil)[:16])
}

func probeHash(payload string) string {
	hash := sha256.Sum256([]byte(payload))
	return base64.StdEncoding.EncodeToString(hash[:])
}
