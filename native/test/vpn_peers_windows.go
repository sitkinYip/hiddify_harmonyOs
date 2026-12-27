// Exercise the shipped endpoint parser, transport and userspace IP stack.
// Listeners are local; no system tunnel, external peer or stored key is used.
package main

import (
	"bytes"
	"context"
	"crypto/ecdh"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/netip"
	"time"

	boxTLS "github.com/sagernet/sing-box/common/tls"
	"github.com/sagernet/sing-box/option"
	ovpn "github.com/sagernet/sing-openvpn"
	sstp "github.com/sagernet/sing-sstp"
	"github.com/sagernet/sing/common/buf"
	"github.com/sagernet/sing/common/logger"
	M "github.com/sagernet/sing/common/metadata"
	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun/tuntest"
)

func testVPNPeers(dir string, output io.Writer) error {
	for _, kind := range []string{"wireguard", "sstp-client", "openvpn-client"} {
		ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
		err := testVPNPeer(ctx, dir, kind)
		cancel()
		if err != nil {
			return fmt.Errorf("%s peer: %w", kind, err)
		}
		fmt.Fprintf(output, "%s loopback authentication and two-way tunneled UDP passed\n", kind)
	}
	return nil
}

func testVPNPeer(ctx context.Context, dir, kind string) error {
	if kind == "wireguard" {
		return testWGPeer(ctx, dir)
	}
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer ln.Close()
	ca, cert, key, err := vpnTestCert()
	if err != nil {
		return err
	}
	password := rand.Text()
	tls := fields{"server_name": "peer.invalid", "certificate": []string{string(ca)}}
	endpoint := fields{"type": kind, "tag": "fixture", "server": "127.0.0.1", "server_port": ln.Addr().(*net.TCPAddr).Port, "username": "fixture", "password": password, "tls": tls}
	if kind == "sstp-client" {
		tls["enabled"] = true
		conf, err := boxTLS.NewServer(ctx, logger.NOP(), option.InboundTLSOptions{Enabled: true, Certificate: []string{string(cert)}, Key: []string{string(key)}})
		if err != nil {
			return err
		}
		defer conf.Close()
		srv, err := sstp.NewServer(sstp.ServerOptions{
			Context: ctx, Logger: logger.NOP(), TLS: conf,
			LocalAddress:      []netip.Prefix{netip.MustParsePrefix("10.8.0.1/24")},
			Users:             []sstp.User{{Username: "fixture", Password: password}},
			NewOutboundQueue:  func(write func([]*buf.Buffer)) sstp.OutboundQueue { return &vpnPeerQueue{write} },
			OnRejectedPackets: func([]sstp.RejectedPacket) {},
		})
		if err != nil {
			return err
		}
		defer srv.Close()
		if err := srv.Start(ln); err != nil {
			return err
		}
		return vpnExchange(ctx, dir, endpoint, func() ([]byte, error) {
			frames, err := srv.ReadDataPackets(ctx)
			if err != nil {
				return nil, err
			}
			if len(frames) == 0 {
				return nil, io.ErrUnexpectedEOF
			}
			packet := bytes.Clone(frames[0].Bytes())
			for _, frame := range frames {
				frame.Release()
			}
			return packet, nil
		}, func(reply []byte) error {
			srv.WriteDataPacketsByDestination([][]byte{reply})
			return nil
		})
	}

	endpoint["network"] = "tcp"
	tls["remote_certificate_tls"] = "server"
	srv, err := ovpn.NewServer(ovpn.ServerOptions{
		Context: ctx, Mode: ovpn.ModeTLS,
		Transport: ovpn.ServerTransportOptions{Listener: ln, Protocol: "tcp"},
		Tunnel:    ovpn.ServerTunnelOptions{AddressPools: []netip.Prefix{netip.MustParsePrefix("10.8.0.0/24")}, Topology: "subnet"},
		TLS:       ovpn.ServerTLSOptions{CertificateAuthority: ovpn.Material{Content: ca}, Certificate: ovpn.Material{Content: cert}, Key: ovpn.Material{Content: key}, VerifyClientCertificate: "none"},
		Authentication: ovpn.ServerAuthenticationOptions{Authenticator: func(_ context.Context, u, p string) error {
			if u != "fixture" || p != password {
				return ovpn.ErrAuthenticationFailed
			}
			return nil
		}},
		NewOutboundQueue: func(write func([]*buf.Buffer)) ovpn.OutboundQueue { return &vpnPeerQueue{write} },
	})
	if err != nil {
		return err
	}
	defer srv.Close()
	if err := srv.Start(); err != nil {
		return err
	}
	return vpnExchange(ctx, dir, endpoint, func() ([]byte, error) {
		packet, err := srv.ReadDataPacket(ctx)
		return packet.Payload, err
	}, srv.WriteDataPacketByDestination)
}

type vpnPeerQueue struct{ send func([]*buf.Buffer) }

func (q *vpnPeerQueue) SetMTU(uint32)                 {}
func (q *vpnPeerQueue) WriteBuffers(bs []*buf.Buffer) { q.send(bs) }
func (q *vpnPeerQueue) Close() error                  { return nil }

func vpnTestCert() (ca, cert, key []byte, err error) {
	authority, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, nil, nil, err
	}
	server, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, nil, nil, err
	}
	root := &x509.Certificate{SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "Loopback CA"},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour),
		BasicConstraintsValid: true, IsCA: true, KeyUsage: x509.KeyUsageCertSign}
	leaf := &x509.Certificate{SerialNumber: big.NewInt(2), Subject: pkix.Name{CommonName: "peer.invalid"},
		NotBefore: root.NotBefore, NotAfter: root.NotAfter, DNSNames: []string{"peer.invalid"},
		KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}}
	rootDER, err := x509.CreateCertificate(rand.Reader, root, root, &authority.PublicKey, authority)
	if err != nil {
		return nil, nil, nil, err
	}
	leafDER, err := x509.CreateCertificate(rand.Reader, leaf, root, &server.PublicKey, authority)
	if err != nil {
		return nil, nil, nil, err
	}
	keyDER, err := x509.MarshalPKCS8PrivateKey(server)
	if err != nil {
		return nil, nil, nil, err
	}
	return pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: rootDER}),
		pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: leafDER}),
		pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: keyDER}), nil
}

// A standard WireGuard server would listen on all host interfaces. Supply its
// UDP bind and in-memory TUN explicitly to keep the fixture entirely local.
type vpnLocalBind struct {
	conn.Bind
	socket *net.UDPConn
}

func (b *vpnLocalBind) Open(port uint16) ([]conn.ReceiveFunc, uint16, error) {
	socket, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: int(port)})
	if err != nil {
		return nil, 0, err
	}
	b.socket = socket
	read := func(packets [][]byte, sizes []int, eps []conn.Endpoint) (int, error) {
		n, addr, err := socket.ReadFromUDPAddrPort(packets[0])
		if err != nil {
			return 0, err
		}
		sizes[0], eps[0] = n, &conn.StdNetEndpoint{AddrPort: addr}
		return 1, nil
	}
	return []conn.ReceiveFunc{read}, socket.LocalAddr().(*net.UDPAddr).AddrPort().Port(), nil
}
func (b *vpnLocalBind) Close() error {
	if b.socket != nil {
		return b.socket.Close()
	}
	return nil
}
func (b *vpnLocalBind) BatchSize() int { return 1 }
func (b *vpnLocalBind) Send(packets [][]byte, ep conn.Endpoint) error {
	dst := ep.(*conn.StdNetEndpoint).AddrPort
	if !dst.Addr().IsLoopback() {
		return errors.New("unexpected peer")
	}
	for _, packet := range packets {
		if _, err := b.socket.WriteToUDPAddrPort(packet, dst); err != nil {
			return err
		}
	}
	return nil
}

func testWGPeer(ctx context.Context, dir string) error {
	server, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		return err
	}
	client, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		return err
	}
	ch := tuntest.NewChannelTUN()
	bind := &vpnLocalBind{Bind: conn.NewStdNetBind()}
	dev := device.NewDevice(ch.TUN(), bind, device.NewLogger(device.LogLevelSilent, ""))
	defer dev.Close()
	if err := dev.IpcSet(fmt.Sprintf("private_key=%x\npublic_key=%x\nallowed_ip=10.8.0.2/32\n", server.Bytes(), client.PublicKey().Bytes())); err != nil {
		return errors.New("WireGuard fixture configuration failed")
	}
	if err := dev.Up(); err != nil {
		return err
	}
	peer := fields{"address": "127.0.0.1", "port": bind.socket.LocalAddr().(*net.UDPAddr).Port, "public_key": base64.StdEncoding.EncodeToString(server.PublicKey().Bytes()), "allowed_ips": []string{"0.0.0.0/0"}}
	// This peer only echoes our UDP token. A startup MTU probe would race
	// the first dial's bind change with its own handshake on the old socket.
	endpoint := fields{"type": "wireguard", "tag": "fixture", "mtu_discovery": false, "address": []string{"10.8.0.2/32"}, "private_key": base64.StdEncoding.EncodeToString(client.Bytes()), "peers": []fields{peer}}
	retries := 0
	return vpnExchange(ctx, dir, endpoint, func() ([]byte, error) {
		var retry <-chan time.Time
		if retries < 4 {
			retry = time.After(200 * time.Millisecond)
		}
		select {
		case packet := <-ch.Inbound:
			return packet, nil
		case <-retry:
			// The userspace stack can accept a write before the peer has
			// processed EventUp. UDP does not retransmit that first packet.
			retries++
			return nil, errRetryDatagram
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}, func(reply []byte) error {
		select {
		case ch.Outbound <- reply:
			return nil
		case <-ctx.Done():
			return ctx.Err()
		}
	})
}

var errRetryDatagram = errors.New("retry fixture UDP datagram")

func vpnExchange(ctx context.Context, dir string, endpoint fields, read func() ([]byte, error), send func([]byte) error) error {
	body, err := json.Marshal(fields{"endpoints": []fields{endpoint}})
	if err != nil {
		return err
	}
	nodes, code := parseNodes(string(body))
	if code != ok || len(nodes) != 1 {
		return fmt.Errorf("import returned %d (%d nodes)", code, len(nodes))
	}
	settings, valid := readSettings("")
	if !valid {
		return errors.New("default settings failed")
	}
	s, code := startProxy(-1, nodes, dir, settings, -1)
	if code != ok {
		return fmt.Errorf("start failed: %d", code)
	}
	defer s.close()
	out := s.proxies.out[0]
	if out == nil || out.Type() != endpoint["type"] {
		return errors.New("wrong outbound selected")
	}
	// This documentation IP exists only inside the peer's userspace tunnel.
	c, err := out.DialContext(ctx, "udp", M.ParseSocksaddr("192.0.2.10:4242"))
	for err != nil && err.Error() == "endpoint is not ready yet" {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(20 * time.Millisecond):
		}
		c, err = out.DialContext(ctx, "udp", M.ParseSocksaddr("192.0.2.10:4242"))
	}
	if err != nil {
		return fmt.Errorf("dial: %w", err)
	}
	defer c.Close()
	deadline, _ := ctx.Deadline()
	if err := c.SetDeadline(deadline); err != nil {
		return err
	}
	token := []byte(rand.Text())
	if _, err := c.Write(token); err != nil {
		return fmt.Errorf("write: %w", err)
	}
	// The userspace engine may send ICMP path MTU discovery first.
	var p []byte
	for {
		p, err = read()
		if errors.Is(err, errRetryDatagram) && ctx.Err() == nil {
			if _, err := c.Write(token); err != nil {
				return fmt.Errorf("retry write: %w", err)
			}
			continue
		}
		if err != nil {
			return fmt.Errorf("server receive: %w", err)
		}
		if len(p) >= 28 && p[0] == 0x45 && p[9] == 17 && bytes.Equal(p[16:20], []byte{192, 0, 2, 10}) && binary.BigEndian.Uint16(p[22:24]) == 4242 {
			break
		}
		if ctx.Err() != nil {
			return ctx.Err()
		}
	}
	if !bytes.Equal(p[28:], token) {
		return errors.New("incorrect inner UDP request")
	}
	// Swapping both addresses and ports preserves the IPv4 and UDP checksums.
	for i := 0; i < 4; i++ {
		p[12+i], p[16+i] = p[16+i], p[12+i]
	}
	for i := 0; i < 2; i++ {
		p[20+i], p[22+i] = p[22+i], p[20+i]
	}
	if err := send(p); err != nil {
		return fmt.Errorf("server send: %w", err)
	}
	buf := make([]byte, 1500)
	n, err := c.Read(buf)
	if err != nil {
		return fmt.Errorf("read: %w", err)
	}
	if !bytes.Equal(buf[:n], token) {
		return errors.New("incorrect inner UDP response")
	}
	return nil
}
