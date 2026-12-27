package main

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"net/netip"
	"regexp"
	"slices"
	"sync/atomic"
)

// Each registration gets a new identity, even when the callback code and
// interface addresses stay the same. Never retain a UID or a tuple cache here.
type ownerBinding struct {
	find func(protocol int32, local, remote netip.AddrPort) string
}

var currentOwner atomic.Pointer[ownerBinding]
var ownerBundlePattern = regexp.MustCompile(`^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$`)

// sing-box logs both successful owner lookups and rule descriptions.
// Provide the same opaque token for rules, lookups and route previews. The
// process-local key is never persisted. No lookup table of apps is retained.
var ownerKey = []byte(rand.Text())

const (
	ownerPrefix = "hdyapp."
	ownerOther  = "#other" // verified UID outside the extension's snapshot
	ownerSelf   = "#self"  // extension verified the UID of the VPN app
	ownerStale  = "#stale" // verified UID, but its selected binding expired
)

func ownerToken(bundle string) string {
	if bundle == "" {
		return ""
	}
	mac := hmac.New(sha256.New, ownerKey)
	mac.Write([]byte(bundle))
	return ownerPrefix + hex.EncodeToString(mac.Sum(nil))
}

func ownerFinderAvailable() bool { return currentOwner.Load() != nil }

func validOwnerBundle(name string) bool {
	return len(name) <= 128 && ownerBundlePattern.MatchString(name)
}

func (b *ownerBinding) lookup(addresses []netip.Addr, protocol int32, source string, sourcePort int32, target string, targetPort int32) string {
	if b == nil || b != currentOwner.Load() || (protocol != 6 && protocol != 17) ||
		sourcePort <= 0 || sourcePort > 65535 || targetPort <= 0 || targetPort > 65535 {
		return ""
	}
	local, err := netip.ParseAddr(source)
	if err != nil || local.Zone() != "" || local.Is4In6() || !local.IsGlobalUnicast() || !slices.Contains(addresses, local) {
		return ""
	}
	remote, err := netip.ParseAddr(target)
	if err != nil || remote.Zone() != "" || remote.Is4In6() || remote.BitLen() != local.BitLen() ||
		!remote.IsGlobalUnicast() || slices.Contains(addresses, remote) {
		return ""
	}
	name := b.find(protocol, netip.AddrPortFrom(local, uint16(sourcePort)), netip.AddrPortFrom(remote, uint16(targetPort)))
	if b != currentOwner.Load() || (name != ownerOther && name != ownerSelf && name != ownerStale && !validOwnerBundle(name)) {
		return ""
	}
	return name
}
