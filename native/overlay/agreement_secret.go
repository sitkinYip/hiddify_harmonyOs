package secret

import "crypto/ecdh"

// HarmonyAgreement is the subset of *ecdh.PrivateKey used by confenc.
// Its device implementation holds only the public key and a HUKS alias.
type HarmonyAgreement interface {
	PublicKey() *ecdh.PublicKey
	ECDH(*ecdh.PublicKey) ([]byte, error)
}

// Set once at process initialization. Windows uses the upstream test API.
var HarmonyRecipient func() (HarmonyAgreement, error)
