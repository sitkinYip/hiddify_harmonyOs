package main

import (
	"encoding/binary"
	"net/netip"
	"testing"
)

func TestNATStages(t *testing.T) {
	for _, local := range []netip.Addr{vpnAddr4, vpnAddr6} {
		var counts natCounters
		next, remote := local.Next(), netip.MustParseAddr("192.0.2.7")
		start := 20
		if local.Is6() {
			remote, start = netip.MustParseAddr("2001:db8::7"), 48
		}
		packet := func(src, dst netip.Addr, flags byte, read bool) {
			b := make([]byte, start+20)
			if local.Is4() {
				b[0], b[9] = 0x45, 6
				binary.BigEndian.PutUint16(b[2:], uint16(len(b)))
				copy(b[12:], src.AsSlice())
				copy(b[16:], dst.AsSlice())
			} else {
				b[0], b[6], b[40] = 0x60, 60, 6
				binary.BigEndian.PutUint16(b[4:], uint16(len(b)-40))
				copy(b[8:], src.AsSlice())
				copy(b[24:], dst.AsSlice())
			}
			b[start+12], b[start+13] = 0x50, flags
			for i := range b {
				counts.natPacket(b[:i], read)
			}
			counts.natPacket(b, read)
		}
		packet(local, remote, 2, true)
		packet(next, local, 2, false)
		packet(local, next, 0x12, true)
		packet(remote, local, 0x12, false)
		packet(local, next, 0x14, true)
		packet(local, remote, 0x10, true)
		if counts.natSyn.Load() != 1 || counts.natWrite.Load() != 1 || counts.natAck.Load() != 1 ||
			counts.natBack.Load() != 1 || counts.natRst.Load() != 1 {
			t.Fatal("NAT stages miscounted")
		}
	}
}

func TestNATDNS(t *testing.T) {
	var counts natCounters
	b := make([]byte, 40)
	b[0], b[3], b[9] = 0x45, 40, 17
	b[23], b[25] = 53, 20
	counts.natPacket(b, true)
	b[21], b[23], b[30] = 53, 0, 0x80
	counts.natPacket(b, false)
	b[6] = 0x20
	counts.natPacket(b, false)
	if counts.dnsReq.Load() != 1 || counts.dnsReply.Load() != 1 {
		t.Fatal("DNS query or response miscounted")
	}
}
