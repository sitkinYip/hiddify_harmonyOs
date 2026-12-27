package main

import (
	"encoding/binary"
	"net/netip"
	"sync/atomic"
)

var (
	vpnAddr4 = netip.MustParseAddr("172.19.0.1")
	vpnAddr6 = netip.MustParseAddr("fdfe:dcba:9876::1")
)

type natCounters struct {
	natFound, natBind, natBindFail            atomic.Uint64
	natSyn, natWrite, natAck, natBack, natRst atomic.Uint64
	dnsReq, dnsReply                          atomic.Uint64
}

func transportData(packet []byte) (byte, []byte) {
	if len(packet) < 20 {
		return 0, nil
	}
	var start, end int
	var proto byte
	switch packet[0] >> 4 {
	case 4:
		start = int(packet[0]&15) * 4
		end = int(binary.BigEndian.Uint16(packet[2:4]))
		proto = packet[9]
		if start < 20 || binary.BigEndian.Uint16(packet[6:8])&0x3fff != 0 {
			return 0, nil
		}
	case 6:
		start = 40
		end = start + int(binary.BigEndian.Uint16(packet[4:6]))
		if end > len(packet) {
			return 0, nil
		}
		proto = packet[6]
		for proto == 0 || proto == 43 || proto == 60 {
			if start+2 > end {
				return 0, nil
			}
			proto = packet[start]
			start += (int(packet[start+1]) + 1) * 8
		}
	default:
		return 0, nil
	}
	if end > len(packet) || start > end {
		return 0, nil
	}
	return proto, packet[start:end]
}

// Count handshake stages only. Do not retain any network endpoints,
// payload, process identities or connection-specific keys.
func (n *natCounters) natPacket(packet []byte, read bool) {
	proto, data := transportData(packet)
	if len(data) < 20 {
		return
	}
	if proto == 17 {
		size := int(binary.BigEndian.Uint16(data[4:6]))
		if size < 20 || size > len(data) {
			return
		}
		if read && binary.BigEndian.Uint16(data[2:4]) == 53 && data[10]&0x80 == 0 {
			n.dnsReq.Add(1)
		} else if !read && binary.BigEndian.Uint16(data[:2]) == 53 && data[10]&0x80 != 0 {
			n.dnsReply.Add(1)
		}
		return
	}
	if proto != 6 || data[13]&6 == 0 || int(data[12]>>4) < 5 || int(data[12]>>4)*4 > len(data) {
		return
	}
	local := vpnAddr4
	offset, size := 12, 4
	if packet[0]>>4 == 6 {
		local, offset, size = vpnAddr6, 8, 16
	}
	src, _ := netip.AddrFromSlice(packet[offset : offset+size])
	dst, _ := netip.AddrFromSlice(packet[offset+size : offset+size*2])
	peer := local.Next()
	flags := data[13] & 0x16 // SYN, RST, ACK
	switch {
	case read && src == local && dst == peer && flags == 0x12:
		n.natAck.Add(1)
	case read && src == local && dst == peer && flags&4 != 0:
		n.natRst.Add(1)
	case read && src == local && flags == 2:
		n.natSyn.Add(1)
	case !read && src == peer && dst == local && flags == 2:
		n.natWrite.Add(1)
	case !read && dst == local && flags == 0x12:
		n.natBack.Add(1)
	}
}
