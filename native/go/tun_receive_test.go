// From upstream/hiddify-core-v6.2.1 with the host Go toolchain:
// go test -mod=readonly -ldflags=-checklinkname=0 ../../native/go/tun_receive.go ../../native/go/tun_receive_test.go
package main

import (
	"bytes"
	"context"
	"io"
	"net/netip"
	"testing"
	"time"

	"github.com/sagernet/gvisor/pkg/tcpip"
	"github.com/sagernet/gvisor/pkg/tcpip/header"
	"github.com/sagernet/gvisor/pkg/tcpip/link/channel"
	"github.com/sagernet/gvisor/pkg/tcpip/stack"
	"github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/logger"
)

type frameReader func([]byte) (int, error)

func (read frameReader) Read(p []byte) (int, error) { return read(p) }

type heldFrames struct {
	stack.NetworkDispatcher
	packets   []*stack.PacketBuffer
	protocols []tcpip.NetworkProtocolNumber
}

func (d *heldFrames) DeliverNetworkPacket(proto tcpip.NetworkProtocolNumber, pkt *stack.PacketBuffer) {
	d.packets = append(d.packets, pkt.IncRef())
	d.protocols = append(d.protocols, proto)
}

func TestReceiveTunOwnsPackets(t *testing.T) {
	link := channel.New(1, 1280, "")
	defer link.Close()
	d := new(heldFrames)
	link.Attach(d)
	defer func() {
		for _, pkt := range d.packets {
			pkt.DecRef()
		}
	}()
	sizes := []int{1280, 1500, 1280, 1280}
	ipv4 := bytes.Repeat([]byte{0x45}, 100)
	ipv6 := bytes.Repeat([]byte{0x60}, 1500)
	frames := [][]byte{ipv4, ipv6, {0x45}, {0x60}}
	i := 0
	receiveTunFrames(frameReader(func(p []byte) (int, error) {
		clear(p)
		if i == len(frames) {
			return 0, io.EOF
		}
		if len(p) != sizes[i] {
			t.Fatalf("read %d got buffer length %d, want MTU %d", i, len(p), sizes[i])
		}
		n := copy(p, frames[i])
		i++
		if i < len(sizes) {
			link.SetMTU(uint32(sizes[i]))
		}
		return n, nil
	}), link, nil)
	if len(d.packets) != 2 || d.protocols[0] != header.IPv4ProtocolNumber || d.protocols[1] != header.IPv6ProtocolNumber {
		t.Fatalf("unexpected packets or malformed input accepted: %v", d.protocols)
	}
	for i, pkt := range d.packets {
		view := pkt.ToView()
		defer view.Release()
		if !bytes.Equal(view.AsSlice(), frames[i]) {
			t.Fatalf("retained packet %d was overwritten", i)
		}
	}
}

func TestReceiveMemoryTunBurst(t *testing.T) {
	device := tun.NewMemoryTun(tun.MemoryTunOptions{MTU: 1500})
	defer device.Close()
	engine, err := tun.NewGo(tun.StackOptions{
		Context: context.Background(), Tun: device,
		TunOptions: tun.Options{MTU: 1500}, Logger: logger.NOP(),
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := engine.Start(); err != nil {
		t.Fatal(err)
	}
	defer engine.Close()
	socket, err := engine.ListenUDP(netip.MustParseAddrPort("198.18.0.2:12345"))
	if err != nil {
		t.Fatal(err)
	}
	defer socket.Close()
	link := channel.New(1, 1500, "")
	defer link.Close()
	// Complete synthetic IPv4 datagrams on the in-memory stack only.
	packet := []byte{0x45, 0, 0, 29, 0, 1, 0, 0, 64, 17, 0x78, 0xb9,
		203, 0, 113, 1, 198, 18, 0, 2, 1, 187, 0x30, 0x39, 0, 9, 0, 0, 0}
	const burst = 32
	receiveTunFrames(frameReader(func(p []byte) (int, error) {
		if packet[28] == burst {
			clear(p)
			return 0, io.EOF
		}
		packet[28]++
		return copy(p, packet), nil
	}), link, device)
	if err := socket.SetReadDeadline(time.Now().Add(2 * time.Second)); err != nil {
		t.Fatal(err)
	}
	var b [1]byte
	for i := 1; i <= burst; i++ {
		if n, err := socket.Read(b[:]); err != nil || n != 1 || b[0] != byte(i) {
			t.Fatalf("datagram %d: read %d bytes, value %d, error %v", i, n, b[0], err)
		}
	}
}

func TestReceiveTunScratchAllocations(t *testing.T) {
	link := channel.New(1, 1500, "")
	defer link.Close()
	const count = 1024
	i := 0
	// Short frames exercise only the input buffer, without any stack allocations.
	source := frameReader(func(p []byte) (int, error) {
		if i == count {
			return 0, io.EOF
		}
		i++
		p[0] = 0x45
		return 1, nil
	})
	allocs := testing.AllocsPerRun(30, func() {
		i = 0
		receiveTunFrames(source, link, nil)
	})
	t.Logf("%d input frames, %.0f scratch allocations", count, allocs)
	if allocs > 1 || i != count {
		t.Fatalf("scratch allocations %.0f, frames %d", allocs, i)
	}
}
