package main

import (
	"bytes"
	"net/netip"

	"github.com/sagernet/sing-tun/gtcpip/header"
	"golang.org/x/sys/unix"
)

var localIP = netip.MustParseAddr("198.18.0.1")
var testIP = netip.MustParseAddr("198.18.0.2")

// The diagnostic simulates only the OS end of a TUN. It exercises the same
// Core parser, gVisor stack, router, local echo and writeback as a VPN.
func check() (code int) {
	// Separate non-blocking pipes avoid network permissions. Each carries
	// just one datagram smaller than PIPE_BUF in a single atomic write.
	var tx, rx [2]int
	if err := unix.Pipe2(tx[:], unix.O_CLOEXEC|unix.O_NONBLOCK); err != nil {
		return testSocketFailed
	}
	defer unix.Close(tx[0])
	defer unix.Close(tx[1])
	if err := unix.Pipe2(rx[:], unix.O_CLOEXEC|unix.O_NONBLOCK); err != nil {
		return testSocketFailed
	}
	defer unix.Close(rx[0])
	defer unix.Close(rx[1])
	s, code := openSession(tx[0], rx[1])
	if code != ok {
		return code
	}
	defer func() {
		if err := s.close(); err != nil && code == checkPassed {
			code = stopFailed
		}
	}()

	const srcPort, dstPort = 31971, 39091
	payload := []byte("hiddify-offline")
	raw := make([]byte, header.IPv4MinimumSize+header.UDPMinimumSize+len(payload))
	ip := header.IPv4(raw)
	ip.Encode(&header.IPv4Fields{
		TotalLength: uint16(len(raw)), TTL: 64, Protocol: uint8(header.UDPProtocolNumber),
		SrcAddr: localIP, DstAddr: testIP,
	})
	ip.SetChecksum(^ip.CalculateChecksum())
	udp := header.UDP(ip.Payload())
	udp.Encode(&header.UDPFields{SrcPort: srcPort, DstPort: dstPort, Length: uint16(len(udp))})
	copy(udp.Payload(), payload)
	udp.SetChecksumFromPayload(ip.SourceAddressSlice(), ip.DestinationAddressSlice())

	if n, err := unix.Write(tx[1], raw); err != nil || n != len(raw) {
		return testWriteFailed
	}
	poll := []unix.PollFd{{Fd: int32(rx[0]), Events: unix.POLLIN}}
	if ready, err := unix.Poll(poll, 2500); err != nil || ready != 1 {
		return testTimeout
	}
	var response [1500]byte
	n, err := unix.Read(rx[0], response[:])
	if err != nil || n != len(raw) {
		return testMismatch
	}
	reply := header.IPv4(response[:n])
	if !reply.IsValid(n) || !reply.IsChecksumValid() ||
		reply.Protocol() != uint8(header.UDPProtocolNumber) ||
		!bytes.Equal(reply.SourceAddressSlice(), testIP.AsSlice()) ||
		!bytes.Equal(reply.DestinationAddressSlice(), localIP.AsSlice()) ||
		len(reply.Payload()) != len(udp) {
		return testMismatch
	}
	datagram := header.UDP(reply.Payload())
	if datagram.SourcePort() != dstPort || datagram.DestinationPort() != srcPort ||
		int(datagram.Length()) != len(udp) || !bytes.Equal(datagram.Payload(), payload) {
		return testMismatch
	}
	return checkPassed
}
