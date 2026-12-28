// Standalone host test used by Test-Loopback.ps1. The test generates IP/TCP
// packets with an independent gVisor client. The proxy fixture checks the
// destination in the actual SOCKS5 handshake and never dials that destination.
package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"net/netip"
	"os"
	"sync/atomic"
	"syscall"
	"time"

	mdns "github.com/miekg/dns"
	"github.com/sagernet/gvisor/pkg/buffer"
	"github.com/sagernet/gvisor/pkg/tcpip"
	"github.com/sagernet/gvisor/pkg/tcpip/adapters/gonet"
	"github.com/sagernet/gvisor/pkg/tcpip/header"
	"github.com/sagernet/gvisor/pkg/tcpip/link/channel"
	"github.com/sagernet/gvisor/pkg/tcpip/stack"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/certificate"
	"github.com/sagernet/sing-box/dns"
	"github.com/sagernet/sing-box/experimental/libbox"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/buf"
	"github.com/sagernet/sing/common/logger"
)

var testIP = netip.MustParseAddr("198.18.0.2")
var output = os.NewFile(uintptr(syscall.Stdout), "report")

// Only the selected proxy name may reach the physical DNS adapter.
var queried, unexpected atomic.Bool

func newBootstrap(_ context.Context, _ log.ContextLogger, tag string, _ option.LocalDNSServerOptions) (adapter.DNSTransport, error) {
	return &fixtureDNS{dns.NewTransportAdapter("local", tag, nil)}, nil
}

type fixtureDNS struct{ dns.TransportAdapter }

func (*fixtureDNS) Start(adapter.StartStage, *adapter.Scope) error { return nil }
func (*fixtureDNS) Reset()                                         {}
func (d *fixtureDNS) ExchangeAsync(ctx context.Context, msg *mdns.Msg, callback func(*mdns.Msg, error)) {
	go func() { callback(d.Exchange(ctx, msg)) }()
}
func (*fixtureDNS) Exchange(_ context.Context, msg *mdns.Msg) (*mdns.Msg, error) {
	if len(msg.Question) != 1 || msg.Question[0].Name != "loop.invalid." {
		unexpected.Store(true)
		return nil, errors.New("unexpected bootstrap query")
	}
	queried.Store(true)
	q := msg.Question[0]
	var result []netip.Addr
	if q.Qtype == mdns.TypeA {
		result = []netip.Addr{netip.MustParseAddr("127.0.0.1")}
	}
	return dns.FixedResponse(msg.Id, q, result, 60), nil
}

type platform struct {
	input, output int
	owner         *ownerBinding
	stackName     string
	afterStart    func()
	afterClose    func()
	addresses     []netip.Addr
	stats         *traffic
}

type wire struct {
	ingress, client *channel.Endpoint
	nat             chan []byte
	stats           *traffic
}

var link *wire

// The host has no VPN handle. Count the overlay's calls and leave the
// listener on loopback. Outbound and proxy sockets must not call this.
func (w *wire) BindVPNListener(fd int) {
	if fd < 0 {
		panic("invalid listener descriptor")
	}
	w.stats.natBind.Add(1)
}

func (p *platform) OpenInterface(opts *tun.Options, _ option.TunPlatformOptions) (tun.Tun, error) {
	p.owner = currentOwner.Load()
	for _, prefix := range append(opts.Inet4Address, opts.Inet6Address...) {
		p.addresses = append(p.addresses, prefix.Addr())
	}
	link = &wire{ingress: channel.New(64, opts.MTU, ""), client: channel.New(64, opts.MTU, ""), stats: p.stats}
	if p.stackName == "mixed" || p.stackName == "system" {
		// The kernel-backed stacks start TCP listeners on the TUN addresses.
		// Supply loopback addresses on this host without creating a real NIC.
		opts.Inet4Address[0] = netip.MustParsePrefix("127.0.0.1/30")
		opts.Inet6Address[0] = netip.MustParsePrefix("::1/126")
		link.nat = make(chan []byte, 8)
	}
	if p.stackName == "sing15" {
		w := link
		memory := tun.NewMemoryTun(tun.MemoryTunOptions{MTU: int(opts.MTU), Outbound: func(packets []*buf.Buffer) {
			defer buf.ReleaseMulti(packets)
			for _, packet := range packets {
				_, _ = w.Write(packet.Bytes())
			}
		}})
		p.afterStart = func() {
			go func() {
				for pkt := w.client.ReadContext(context.Background()); pkt != nil; pkt = w.client.ReadContext(context.Background()) {
					v := pkt.ToView()
					w.stats.up.Add(uint64(v.Size()))
					_, err := memory.Write(v.AsSlice())
					v.Release()
					pkt.DecRef()
					if err != nil {
						return
					}
				}
			}()
		}
		p.afterClose = func() { _ = w.Close() }
		return memory, nil
	}
	return link, nil
}

func (w *wire) NewEndpoint() (stack.LinkEndpoint, stack.NICOptions, error) {
	return w.ingress, stack.NICOptions{}, nil
}
func (w *wire) Start() error {
	if w.nat != nil {
		return nil
	}
	go w.pump(w.client, w.ingress, true)
	go w.pump(w.ingress, w.client, false)
	return nil
}

func (w *wire) pump(from, to *channel.Endpoint, up bool) {
	for {
		pkt := from.ReadContext(context.Background())
		if pkt == nil {
			return
		}
		view := pkt.ToView()
		if up {
			w.stats.up.Add(uint64(view.Size()))
		} else {
			w.stats.down.Add(uint64(view.Size()))
			w.stats.recordReply(view.AsSlice())
		}
		inject(to, view.AsSlice())
		view.Release()
		pkt.DecRef()
	}
}

func inject(to *channel.Endpoint, frame []byte) {
	proto := header.IPv4ProtocolNumber
	if header.IPVersion(frame) == header.IPv6Version {
		proto = header.IPv6ProtocolNumber
	}
	pkt := stack.NewPacketBuffer(stack.PacketBufferOptions{Payload: buffer.MakeWithData(bytes.Clone(frame))})
	to.InjectInbound(proto, pkt)
	pkt.DecRef()
}

func (w *wire) Name() (string, error) { return "hdy0", nil }
func (w *wire) Read(b []byte) (int, error) {
	if w.nat == nil {
		return 0, errors.ErrUnsupported
	}
	pkt := w.client.ReadContext(context.Background())
	if pkt == nil {
		return 0, os.ErrClosed
	}
	v := pkt.ToView()
	n := copy(b, v.AsSlice())
	v.Release()
	pkt.DecRef()
	w.stats.up.Add(uint64(n))
	return n, nil
}
func (w *wire) Write(frame []byte) (int, error) {
	w.stats.down.Add(uint64(len(frame)))
	if w.nat != nil && ((len(frame) >= 40 && frame[0]>>4 == 4 && frame[9] == 6) ||
		(len(frame) >= 60 && frame[0]>>4 == 6 && frame[6] == 6)) {
		select {
		case w.nat <- bytes.Clone(frame):
		default:
		}
		return len(frame), nil
	}
	w.stats.recordReply(frame)
	inject(w.client, frame)
	return len(frame), nil
}
func (w *wire) WritePacket(pkt *stack.PacketBuffer) (int, error) {
	v := pkt.ToView()
	defer v.Release()
	return w.Write(v.AsSlice())
}
func (w *wire) UpdateOptions(tun.Options) error { return errors.ErrUnsupported }
func (w *wire) Close() error                    { w.ingress.Close(); w.client.Close(); return nil }

func proxyReply(ln net.Listener, expected netip.Addr, port uint16) error {
	c, err := ln.Accept()
	if err != nil {
		return err
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(5 * time.Second))
	var hello [3]byte
	if _, err = io.ReadFull(c, hello[:]); err != nil || hello != [3]byte{5, 1, 0} {
		return errors.New("bad greeting")
	}
	if _, err = c.Write([]byte{5, 0}); err != nil {
		return err
	}
	family := byte(1)
	if expected.Is6() {
		family = 4
	}
	target := append([]byte{5, 1, 0, family}, expected.AsSlice()...)
	target = binary.BigEndian.AppendUint16(target, port)
	request := make([]byte, len(target))
	if _, err = io.ReadFull(c, request); err != nil || !bytes.Equal(request, target) {
		return errors.New("unexpected SOCKS5 destination")
	}
	if _, err = c.Write([]byte{5, 0, 0, 1, 127, 0, 0, 1, 0, 0}); err != nil {
		return err
	}
	if expected == netip.MustParseAddr("1.1.1.1") {
		// Check the TLS destination, reject the handshake and verify that
		// there is no fallback to sending this query to the physical DNS.
		var sni string
		server := tls.Server(c, &tls.Config{
			GetCertificate: func(hello *tls.ClientHelloInfo) (*tls.Certificate, error) {
				sni = hello.ServerName
				return nil, errors.New("intentional handshake rejection")
			},
		})
		if err = server.Handshake(); err == nil || sni != "cloudflare-dns.com" {
			return errors.New("unexpected DNS TLS destination")
		}
		return nil
	}
	var data [4]byte
	if _, err = io.ReadFull(c, data[:]); err != nil || string(data[:]) != "ping" {
		return errors.New("missing TCP payload")
	}
	// Exercise the pressure callback between the client's request and our
	// reply. A forced network reset would lose this already-open stream.
	report := command(`{"op":"memoryPressure","index":1}`)
	if report.Code != 0 || report.Memory == nil || report.Memory.After.GC <= report.Memory.Before.GC {
		return fmt.Errorf("runtime failed to trim: %d", report.Code)
	}
	_, err = c.Write([]byte("pong"))
	return err
}

// Check the system stack's translated SYN, then emulate local delivery to
// its real listener. No packet is sent to the destination outside the fixture.
func transferNAT(ctx context.Context, client *stack.Stack, target tcpip.FullAddress, network tcpip.NetworkProtocolNumber, ipv6 bool) (net.Conn, error) {
	dialCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	go func() {
		conn, _ := gonet.DialContextTCP(dialCtx, client, target, network)
		if conn != nil {
			_ = conn.Close()
		}
	}()
	for {
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case syn := <-link.nat:
			if (syn[0]>>4 == 6) != ipv6 {
				continue
			}
			offset, addr, proto := 20, netip.MustParseAddr("127.0.0.1"), "tcp4"
			if ipv6 {
				offset, addr, proto = 40, netip.IPv6Loopback(), "tcp6"
			}
			local := binary.BigEndian.Uint16(syn[offset:])
			remote := binary.BigEndian.Uint16(syn[offset+2:])
			if !bytes.Equal(syn[offset-addr.BitLen()/8:offset], addr.AsSlice()) || syn[offset+13]&2 == 0 || local < 10000 || remote == 0 {
				return nil, errors.New("invalid loopback NAT mapping")
			}
			d := net.Dialer{LocalAddr: net.TCPAddrFromAddrPort(netip.AddrPortFrom(addr, local))}
			conn, err := d.DialContext(ctx, proto, netip.AddrPortFrom(addr, remote).String())
			if err == nil {
				_ = conn.(*net.TCPConn).SetLinger(0)
			}
			return conn, err
		}
	}
}

func transfer(ln net.Listener, client *stack.Stack, src, dst netip.Addr) error {
	network := header.IPv4ProtocolNumber
	if dst.Is6() {
		network = header.IPv6ProtocolNumber
	}
	local := tun.AddressFromAddr(src)
	if err := client.AddProtocolAddress(tun.DefaultNIC, tcpip.ProtocolAddress{Protocol: network, AddressWithPrefix: local.WithPrefix()}, stack.AddressProperties{}); err != nil {
		return errors.New(err.String())
	}
	target := tcpip.FullAddress{NIC: tun.DefaultNIC, Addr: tun.AddressFromAddr(dst), Port: 443}
	answer := make(chan error, 1)
	go func() { answer <- proxyReply(ln, dst, target.Port) }()
	ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
	defer cancel()
	bind := tcpip.FullAddress{NIC: tun.DefaultNIC, Addr: local, Port: 49151}
	if dst.Is6() {
		bind.Port++
	}
	var conn net.Conn
	var err error
	if link.nat != nil {
		conn, err = transferNAT(ctx, client, target, network, dst.Is6())
	} else {
		conn, err = gonet.DialTCPWithBind(ctx, client, bind, target, network)
	}
	if err != nil {
		select {
		case proxyErr := <-answer:
			return errors.Join(err, proxyErr)
		default:
		}
		return err
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(5 * time.Second))
	port := conn.LocalAddr().(*net.TCPAddr).Port
	if link.stats.hasReply(port) {
		return errors.New("TCP handshake counted as a reply")
	}
	if _, err = conn.Write([]byte("ping")); err != nil {
		return err
	}
	var reply [4]byte
	if _, err = io.ReadFull(conn, reply[:]); err != nil || string(reply[:]) != "pong" {
		return errors.New("no proxied reply")
	}
	if link.nat == nil && (!link.stats.hasReply(port) || link.stats.hasReply(port+2)) {
		return errors.New("wrong local port marked for the TCP reply")
	}
	return <-answer
}

func testDNS(ln net.Listener, client *stack.Stack, stats *traffic) error {
	dst := tcpip.FullAddress{NIC: tun.DefaultNIC, Addr: tun.AddressFromAddr(netip.MustParseAddr("172.19.0.2")), Port: 53}
	conn, err := gonet.DialUDP(client, nil, &dst, header.IPv4ProtocolNumber)
	if err != nil {
		return err
	}
	defer conn.Close()
	query, err := new(mdns.Msg).SetQuestion("site.invalid.", mdns.TypeA).Pack()
	if err != nil {
		return err
	}
	if _, err = conn.Write(query); err != nil {
		return err
	}
	if err = ln.(*net.TCPListener).SetDeadline(time.Now().Add(5 * time.Second)); err != nil {
		return err
	}
	if err = proxyReply(ln, netip.MustParseAddr("1.1.1.1"), 443); err != nil {
		return err
	}
	deadline := time.Now().Add(2 * time.Second)
	// ObserveLookupFailure publishes the count and category in two atomics.
	for (stats.lookups.Load() == 0 || stats.lastError.Load() == 0) && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if stats.lookups.Load() == 0 || stats.lastError.Load() == 0 {
		return errors.New("missing DNS failure event")
	}
	fmt.Fprintln(output, "VPN DNS reached the TLS fixture via SOCKS5 and recorded the rejection")
	return nil
}

func run(stackName string) error {
	queried.Store(false)
	unexpected.Store(false)
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer ln.Close()
	const profile = `{"outbounds":[
	  {"type":"socks","tag":"not-selected","server":"127.0.0.1","server_port":1},
	  {"type":"socks","tag":"selected","server":"loop.invalid","server_port":%d},
	  {"type":"direct","tag":"bypass"}
	]}`
	s, code := openWithSettings(1, fmt.Sprintf(profile, ln.Addr().(*net.TCPAddr).Port), "selected", os.TempDir(),
		fmt.Sprintf(`{"tunImplementation":%q}`, stackName))
	if code != 0 {
		return fmt.Errorf("start error %d", code)
	}
	defer s.close()
	active = s
	defer func() { active = nil }()
	if command(`{"op":"memoryPressure","index":3}`).Code != badRequest {
		return errors.New("unrecognized memory level accepted")
	}
	read := map[string]uint64{}
	s.stats.sampleMemory(read, 0)
	if read["mapped"] == 0 || read["routines"] == 0 {
		return errors.New("missing Go counters")
	}
	next := map[string]uint64{}
	s.stats.sampleMemory(next, 59)
	if len(next) != 0 {
		return errors.New("sample rate limit ignored")
	}
	s.stats.sampleMemory(next, 60)
	if next["mapped"] == 0 {
		return errors.New("sample rate limit did not reset")
	}
	client, err := tun.NewGVisorStack(link.client)
	if err != nil {
		return err
	}
	defer client.Close()
	for _, pair := range [][2]string{{"172.19.0.1", "192.0.2.2"}, {"fdfe:dcba:9876::1", "2001:db8::2"}} {
		if err := transfer(ln, client, netip.MustParseAddr(pair[0]), netip.MustParseAddr(pair[1])); err != nil {
			return err
		}
		fmt.Fprintln(output, "Virtual TCP through loopback SOCKS5 passed for", pair[1])

	}
	if err = testDNS(ln, client, s.stats); err != nil {
		return err
	}
	// Any automatic connectivity probes must also fail the test, even when
	// the initial SOCKS handshakes won the race to our local listener.
	if err = ln.(*net.TCPListener).SetDeadline(time.Now().Add(400 * time.Millisecond)); err != nil {
		return err
	}
	if extra, err := ln.Accept(); err == nil {
		extra.Close()
		return errors.New("unexpected background probe")
	} else if !errors.Is(err, os.ErrDeadlineExceeded) {
		return err
	}
	up, down, answered := s.stats.up.Load(), s.stats.down.Load(), s.stats.answered.Load()
	var listeners uint64
	if stackName == "mixed" || stackName == "system" {
		listeners = 2
	}
	if count := s.stats.natBind.Load(); count != listeners {
		return fmt.Errorf("kernel TCP listener callbacks %d, want %d", count, listeners)
	}
	fmt.Fprintf(output, "up=%d down=%d answered=%d\n", up, down, answered)
	if up == 0 || down == 0 || answered != 2 {
		return errors.New("missing traffic or answer events")
	}
	if !queried.Load() || unexpected.Load() {
		return errors.New("incorrect bootstrap requests")
	}
	return nil
}

func main() {
	// Fail the build if the Windows test-only overlay is missing.
	if !tun.LoopbackWithoutFirewall {
		panic("missing loopback firewall stub")
	}
	if len(os.Args) == 2 && os.Args[1] == "-memory" {
		if err := memoryRun(); err != nil {
			fmt.Fprintln(output, err)
			os.Exit(1)
		}
		return
	}
	if len(os.Args) == 2 && os.Args[1] == "-stacks" {
		checkStacks()
		return
	}
	if err := testMixed(); err != nil {
		fmt.Fprintln(output, err)
		os.Exit(1)
	}
	if err := testProfileFetch(); err != nil {
		fmt.Fprintln(output, err)
		os.Exit(1)
	}
	if err := testBlocker(); err != nil {
		fmt.Fprintln(output, err)
		os.Exit(1)
	}
	if err := testController(); err != nil {
		fmt.Fprintln(output, err)
		os.Exit(1)
	}
	if err := testVPNPeers(os.TempDir(), output); err != nil {
		fmt.Fprintln(output, err)
		os.Exit(1)
	}
	for _, check := range []func() error{testMetadata, testConnections, testRouteProbe, testChecks, testProfileGraph, testJournal, testPathJournal, func() error { return testKeepTop(os.TempDir(), output) }} {
		if err := check(); err != nil {
			fmt.Fprintln(output, err)
			os.Exit(1)
		}
	}
	if err := testUnlockProvider(); err != nil {
		fmt.Fprintln(output, err)
		os.Exit(1)
	}
	if err := testRouting(); err != nil {
		fmt.Fprintln(output, err)
		os.Exit(1)
	}
	if err := chainTests(); err != nil {
		fmt.Fprintln(output, err)
		os.Exit(1)
	}
	bandwidthTests()
	policyTests()
	udpRotation()
	if err := providerTests(); err != nil {
		fmt.Fprintln(output, err)
		os.Exit(1)
	}
	checkStacks()
}

func checkStacks() {
	if err := testOwnerRouting(); err != nil {
		fmt.Fprintln(output, err)
		os.Exit(1)
	}
	for _, raw := range []string{`{"certificateStore":"none"}`, `{"tunImplementation":"unknown"}`} {
		if _, ok := readSettings(raw); ok {
			fmt.Fprintln(output, "unsupported transport options accepted")
			os.Exit(1)
		}
	}
	for _, name := range []string{"system", "chrome", "mozilla"} {
		s, valid := readSettings(fmt.Sprintf(`{"certificateStore":%q}`, name))
		ctx := libbox.BaseContext(nil)
		cfg, code := s.platformProfile(ctx, false, os.TempDir())
		if !valid || code != ok || cfg.Certificate == nil || cfg.Certificate.Store != name {
			fmt.Fprintln(output, "certificate settings mismatch:", name, code)
			os.Exit(1)
		}
		store, err := certificate.NewStore(ctx, nil, *cfg.Certificate)
		if err != nil || store.Pool() == nil || store.StoreKind() != name || (name != "system" && len(store.Pool().Subjects()) == 0) {
			fmt.Fprintln(output, "failed to initialize certificate store:", name, err)
			os.Exit(1)
		}
	}
	fmt.Fprintln(output, "Certificate stores: system, chrome and mozilla loaded, unknown settings rejected")
	for _, stack := range []string{"gvisor", "sing15", "mixed", "system"} {
		fmt.Fprintln(output, "Testing TUN stack:", stack)
		if err := run(stack); err != nil {
			fmt.Fprintln(output, stack, err)
			os.Exit(1)
		}
	}
}
