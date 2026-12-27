package main

/*
#cgo LDFLAGS: -lhuks_ndk.z
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <huks/native_huks_api.h>
#include <huks/native_huks_param.h>

static uint8_t keyName[] = "Hiddify.ConfigRecipient.v1";
static const struct OH_Huks_Blob keyAlias = { sizeof(keyName)-1, keyName };

static int receiverParams(struct OH_Huks_ParamSet **set, bool create) {
    struct OH_Huks_Param items[] = {
        { .tag = OH_HUKS_TAG_ALGORITHM, .uint32Param = OH_HUKS_ALG_X25519 },
        { .tag = OH_HUKS_TAG_PURPOSE, .uint32Param = OH_HUKS_KEY_PURPOSE_AGREE },
        { .tag = OH_HUKS_TAG_KEY_SIZE, .uint32Param = OH_HUKS_CURVE25519_KEY_SIZE_256 },
        { .tag = OH_HUKS_TAG_DIGEST, .uint32Param = OH_HUKS_DIGEST_NONE },
        { .tag = OH_HUKS_TAG_KEY_OVERRIDE, .boolParam = false }
    };
    int rc = OH_Huks_InitParamSet(set).errorCode;
    if (!rc) rc = OH_Huks_AddParams(*set, items, create ? 5 : 4).errorCode;
    if (!rc) rc = OH_Huks_BuildParamSet(set).errorCode;
    return rc;
}

// Creation is explicit. Missing, unavailable, and locked are distinct.
static int receiverPublic(uint8_t *out, bool create, int *stage, int *code) {
    struct OH_Huks_ParamSet *set = NULL;
    struct OH_Huks_Blob pub = { 128, out };
    *stage = 1;
    int rc = receiverParams(&set, false);
    if (!rc) {
        *stage = 2;
        rc = OH_Huks_IsKeyItemExist(&keyAlias, set).errorCode;
    }
    if (*stage == 2 && rc == OH_HUKS_ERR_CODE_ITEM_NOT_EXIST && create) {
        *stage = 3;
        struct OH_Huks_ParamSet *gen = NULL;
        rc = receiverParams(&gen, true);
        if (!rc) {
            *stage = 4;
            rc = OH_Huks_GenerateKeyItem(&keyAlias, gen, NULL).errorCode;
            if (rc == OH_HUKS_ERR_CODE_KEY_ALREADY_EXIST) rc = 0;
        }
        if (gen) OH_Huks_FreeParamSet(&gen);
    }
    // Unlike the existence check, ExportPublicKeyItem validates paramSet.
    // Keep a complete X25519 set alive until it has returned the SPKI.
    if (!rc) {
        *stage = 5;
        rc = OH_Huks_ExportPublicKeyItem(&keyAlias, set, &pub).errorCode;
    }
    if (set) OH_Huks_FreeParamSet(&set);
    *code = rc;
    return rc ? 0 : (int)pub.size;
}

static int receiverAgree(uint8_t *der, uint32_t n, uint8_t *out, int *stage, int *code) {
    struct OH_Huks_ParamSet *set = NULL;
    uint64_t token = 0;
    struct OH_Huks_Blob handle = { sizeof(token), (uint8_t *)&token };
    struct OH_Huks_Blob peer = { n, der }, result = { 256, out };
    *stage = 8;
    int rc = receiverParams(&set, false);
    if (!rc) {
        *stage = 9;
        rc = OH_Huks_InitSession(&keyAlias, set, &handle, NULL).errorCode;
    }
    if (!rc) {
        *stage = 10;
        uint8_t scratch[256] = {0};
        struct OH_Huks_Blob intermediate = { sizeof(scratch), scratch };
        rc = OH_Huks_UpdateSession(&handle, set, &peer, &intermediate).errorCode;
        if (!rc) {
            *stage = 11;
            uint8_t marker = 0;
            struct OH_Huks_Blob finish = {1, &marker};
            rc = OH_Huks_FinishSession(&handle, set, &finish, &result).errorCode;
        }
        if (rc != 0) OH_Huks_AbortSession(&handle, NULL);
    }
    if (set) OH_Huks_FreeParamSet(&set);
    *code = rc;
    return rc ? 0 : (int)result.size;
}
*/
import "C"

import (
	"crypto/ecdh"
	"crypto/subtle"
	"crypto/x509"

	"github.com/sagernet/sing-box/hiddify/secret"
)

type hardwareRecipient struct {
	public *ecdh.PublicKey
	raw    bool
}

func (r hardwareRecipient) PublicKey() *ecdh.PublicKey { return r.public }

func (r hardwareRecipient) ECDH(peer *ecdh.PublicKey) ([]byte, error) {
	if peer == nil || peer.Curve() != ecdh.X25519() {
		return nil, secret.ErrNoPrivateKey
	}
	der := peer.Bytes()
	if !r.raw {
		var err error
		der, err = x509.MarshalPKIXPublicKey(peer)
		if err != nil {
			return nil, err
		}
	}
	var stage, code C.int
	out := make([]byte, 256)
	defer clear(out)
	n := int(C.receiverAgree((*C.uint8_t)(&der[0]), C.uint32_t(len(der)), (*C.uint8_t)(&out[0]), &stage, &code))
	if code != 0 {
		recordReceiverIssue(int(stage), int(code))
		return nil, secret.ErrNoPrivateKey
	}
	if n != 32 || subtle.ConstantTimeCompare(out[:32], make([]byte, 32)) == 1 {
		recordReceiverIssue(12, n)
		return nil, secret.ErrNoPrivateKey
	}
	return append([]byte(nil), out[:32]...), nil
}

func deviceRecipient(create bool) (secret.HarmonyAgreement, error) {
	var der [128]byte
	var stage, code C.int
	n := int(C.receiverPublic((*C.uint8_t)(&der[0]), C.bool(create), &stage, &code))
	if n <= 0 || n > len(der) {
		recordReceiverIssue(int(stage), int(code))
		return nil, secret.ErrNoPrivateKey
	}
	// API 26 devices may use native X25519 public keys in both directions.
	// Keep SPKI support for key stores that use the encoded format.
	if n == 32 {
		if public, err := ecdh.X25519().NewPublicKey(der[:n]); err == nil {
			return hardwareRecipient{public: public, raw: true}, nil
		}
		recordReceiverIssue(6, n)
		return nil, secret.ErrNoPrivateKey
	}
	key, err := x509.ParsePKIXPublicKey(der[:n])
	public, ok := key.(*ecdh.PublicKey)
	if err != nil || !ok || public.Curve() != ecdh.X25519() {
		recordReceiverIssue(6, n)
		return nil, secret.ErrNoPrivateKey
	}
	return hardwareRecipient{public: public}, nil
}

func init() {
	secret.HarmonyRecipient = func() (secret.HarmonyAgreement, error) { return deviceRecipient(false) }
	configRecipient = func(create bool) string {
		key, err := deviceRecipient(create)
		if err != nil {
			return ""
		}
		return secret.Encode(key.PublicKey().Bytes())
	}
}
