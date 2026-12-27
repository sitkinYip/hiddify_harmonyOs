package main

import (
	"net/netip"
	"strings"
	"testing"
)

func TestOwnerInput(t *testing.T) {
	const v4, v6 = "172.19.0.1", "fdfe:dcba:9876::1"
	const remote4, remote6 = "192.0.2.5", "2001:db8::5"
	addrs := []netip.Addr{netip.MustParseAddr(v4), netip.MustParseAddr(v6)}
	var calls int
	binding := &ownerBinding{find: func(protocol int32, local, remote netip.AddrPort) string {
		calls++
		if local.Port() != 65535 || remote.Port() != 443 || local.Addr().Is4() != remote.Addr().Is4() {
			t.Fatal("lookup changed the tuple")
		}
		return "org.example.App_1"
	}}
	defer currentOwner.Store(nil)
	if ownerFinderAvailable() || binding.lookup(addrs, 6, v4, 65535, remote4, 443) != "" {
		t.Fatal("unregistered lookup")
	}
	currentOwner.Store(binding)
	for _, protocol := range []int32{6, 17} {
		for _, endpoints := range [][2]string{{v4, remote4}, {v6, remote6}, {v4, "198.18.0.1"}} {
			if binding.lookup(addrs, protocol, endpoints[0], 65535, endpoints[1], 443) != "org.example.App_1" {
				t.Fatal("valid tuple rejected")
			}
		}
	}
	for _, pair := range [][2]string{
		{"127.0.0.1", remote4}, {"172.19.0.3", remote4}, {v4, "example.com"}, {v4, remote6},
		{v6, remote4}, {v4, v4}, {v4, "0.0.0.0"}, {v4, "224.0.0.251"}, {v6, "::1"},
		{v6, remote6 + "%2"}, {v6, "::ffff:" + remote4}, {v6 + "%1", remote6},
	} {
		binding.lookup(addrs, 6, pair[0], 65535, pair[1], 443)
	}
	for _, bad := range []int32{-1, 0, 65536} {
		binding.lookup(addrs, 6, v4, bad, remote4, 443)
		binding.lookup(addrs, 17, v6, 65535, remote6, bad)
	}
	binding.lookup(addrs, 1, v4, 65535, remote4, 443)
	binding.lookup(nil, 6, v4, 65535, remote4, 443)
	if calls != 6 {
		t.Fatalf("unexpected callback count %d", calls)
	}
}

func TestOwnerResults(t *testing.T) {
	defer currentOwner.Store(nil)
	addrs := []netip.Addr{netip.MustParseAddr("172.19.0.1")}
	for _, value := range []string{"", "uid:123", "org.example\x00", "org. name", "app", "1org.app",
		"org..example", "org.example.", "org.*", "org." + strings.Repeat("x", 125)} {
		b := &ownerBinding{find: func(int32, netip.AddrPort, netip.AddrPort) string { return value }}
		currentOwner.Store(b)
		if b.lookup(addrs, 6, "172.19.0.1", 50100, "192.0.2.5", 80) != "" {
			t.Fatal("malformed result accepted")
		}
	}
}

func TestOwnerMarkers(t *testing.T) {
	defer currentOwner.Store(nil)
	addrs := []netip.Addr{netip.MustParseAddr("172.19.0.1")}
	tokens := map[string]bool{"": true}
	for _, marker := range []string{ownerStale, ownerSelf, ownerOther} {
		b := &ownerBinding{find: func(int32, netip.AddrPort, netip.AddrPort) string { return marker }}
		currentOwner.Store(b)
		name := b.lookup(addrs, 17, "172.19.0.1", 55001, "192.0.2.5", 53)
		if name != marker || validOwnerBundle(name) || tokens[ownerToken(name)] {
			t.Fatal("reserved owner case rejected, exposed or aliased")
		}
		tokens[ownerToken(name)] = true
	}
}

func TestOwnerRetiredWhileWaiting(t *testing.T) {
	defer currentOwner.Store(nil)
	const count = 16
	started, resume, done := make(chan struct{}, count), make(chan struct{}), make(chan string, count)
	binding := &ownerBinding{find: func(int32, netip.AddrPort, netip.AddrPort) string {
		started <- struct{}{}
		<-resume
		return "org.example.late"
	}}
	currentOwner.Store(binding)
	addrs := []netip.Addr{netip.MustParseAddr("172.19.0.1")}
	for range count {
		go func() { done <- binding.lookup(addrs, 17, "172.19.0.1", 50101, "192.0.2.5", 80) }()
	}
	for range count {
		<-started
	}
	currentOwner.Store(nil)
	currentOwner.Store(&ownerBinding{find: binding.find})
	close(resume)
	for range count {
		if <-done != "" {
			t.Fatal("binding leaked across a restart")
		}
	}
}
