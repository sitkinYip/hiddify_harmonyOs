// A real SOCKS5 UDP association on loopback. TCP CONNECT is restricted
// to the test's own HTTPS server. No packet leaves the host.
package main

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"strings"
	"time"

	"github.com/sagernet/gvisor/pkg/tcpip"
	"github.com/sagernet/gvisor/pkg/tcpip/adapters/gonet"
	"github.com/sagernet/gvisor/pkg/tcpip/header"
	"github.com/sagernet/sing-tun"
)

func udpFixture(target string, id byte) net.Listener {
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		panic(err)
	}
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			go serveAssociation(conn, target, id)
		}
	}()
	return listener
}

func serveAssociation(conn net.Conn, target string, id byte) {
	defer conn.Close()
	deadline := time.Now().Add(8 * time.Second)
	conn.SetDeadline(deadline)
	var hello [3]byte
	if _, err := io.ReadFull(conn, hello[:]); err != nil || hello != [3]byte{5, 1, 0} {
		return
	}
	if _, err := conn.Write([]byte{5, 0}); err != nil {
		return
	}
	var request [10]byte
	if _, err := io.ReadFull(conn, request[:]); err != nil || request[0] != 5 || request[3] != 1 {
		return
	}
	answer := []byte{5, 0, 0, 1, 127, 0, 0, 1, 0, 0}
	switch request[1] {
	case 1: // health check
		host := net.IP(request[4:8])
		if !host.IsLoopback() || fmt.Sprintf("%s:%d", host, binary.BigEndian.Uint16(request[8:])) != target {
			return
		}
		upstream, err := net.DialTimeout("tcp4", target, time.Second)
		if err != nil {
			return
		}
		defer upstream.Close()
		upstream.SetDeadline(deadline)
		if _, err = conn.Write(answer); err != nil {
			return
		}
		go func() { _, _ = io.Copy(upstream, conn) }()
		_, _ = io.Copy(conn, upstream)
	case 3: // UDP ASSOCIATE
		udp, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
		if err != nil {
			panic(err)
		}
		defer udp.Close()
		udp.SetDeadline(deadline)
		binary.BigEndian.PutUint16(answer[8:], uint16(udp.LocalAddr().(*net.UDPAddr).Port))
		if _, err = conn.Write(answer); err != nil {
			return
		}
		want := []byte{0, 0, 0, 1, 192, 0, 2, 8, 0x27, 0x0f, 'x'}
		var packet [64]byte
		for range 2 {
			n, src, err := udp.ReadFromUDP(packet[:])
			if err != nil || !src.IP.IsLoopback() || !bytes.Equal(packet[:n], want) {
				return
			}
			packet[n-1] = id
			if _, err = udp.WriteToUDP(packet[:n], src); err != nil {
				return
			}
		}
		// The TCP control channel must remain open until the final reply
		// reaches the client. Let the client close the association.
		_, _ = io.Copy(io.Discard, conn)
	}
}

func udpRotation() {
	target := httptest.NewTLSServer(http.HandlerFunc(testHTTP))
	defer target.Close()
	var members []fields
	for _, id := range []byte{'A', 'B', 'C'} {
		listener := udpFixture(strings.TrimPrefix(target.URL, "https://"), id)
		defer listener.Close()
		node := fields{"type": "socks", "tag": string(id), "server": "127.0.0.1",
			"server_port": listener.Addr().(*net.TCPAddr).Port}
		if id == 'A' {
			node["network"] = "tcp" // healthy but never eligible for UDP
		}
		members = append(members, node)
	}
	profile, _ := json.Marshal(fields{"outbounds": members})
	options, _ := json.Marshal(fields{"autoMode": "spread", "balancerStrategy": "round-robin", "testUrl": target.URL + "/generate_204"})
	session, code := openWithSettings(1, string(profile), autoTag, os.TempDir(), string(options))
	if code != ok {
		panic(fmt.Sprintf("UDP startup code %d", code))
	}
	active = session
	defer func() { active = nil; session.close() }()
	state := policyWait()
	expectDistribution(state)
	expectRecent(-1)
	for _, delay := range state.Delays {
		if delay <= 0 {
			panic(fmt.Sprintf("UDP proxy health check failed: %v", state.Delays))
		}
	}
	client := policyClient()
	defer client.Close()
	dst := tcpip.FullAddress{NIC: tun.DefaultNIC, Addr: tun.AddressFromAddr(netip.MustParseAddr("192.0.2.8")), Port: 9999}
	var ids [6]byte
	for i := range ids {
		conn, err := gonet.DialUDP(client, nil, &dst, header.IPv4ProtocolNumber)
		if err != nil {
			panic(err)
		}
		defer conn.Close()
		conn.SetDeadline(time.Now().Add(2 * time.Second))
		for pass := range 2 {
			if _, err := conn.Write([]byte{'x'}); err != nil {
				panic(err)
			}
			var reply [1]byte
			if _, err := io.ReadFull(conn, reply[:]); err != nil {
				panic(err)
			}
			if pass == 0 {
				ids[i] = reply[0]
			} else if reply[0] != ids[i] {
				panic("reassigned an established UDP flow")
			}
			expectRecent(int(reply[0] - 'A'))
		}
	}
	if sequence := string(ids[:]); sequence != "BCBCBC" && sequence != "CBCBCB" {
		panic(fmt.Sprintf("expected alternating UDP members B/C, got %q", sequence))
	}
	fmt.Fprintln(output, "TUN UDP rotation skipped the TCP-only member and retained two packets per flow:", string(ids[:]))
}
