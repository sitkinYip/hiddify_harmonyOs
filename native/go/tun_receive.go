package main

import (
	"io"

	"github.com/sagernet/gvisor/pkg/buffer"
	"github.com/sagernet/gvisor/pkg/tcpip/header"
	"github.com/sagernet/gvisor/pkg/tcpip/link/channel"
	"github.com/sagernet/gvisor/pkg/tcpip/stack"
	"github.com/sagernet/sing-tun"
)

func receiveTunFrames(source io.Reader, link *channel.Endpoint, memory *tun.MemoryTun) {
	// One reader owns this scratch space. Both MemoryTun.Write and
	// buffer.MakeWithData copy the bytes before the next read.
	var frame []byte
	for {
		mtu := int(link.MTU())
		if cap(frame) < mtu {
			frame = make([]byte, mtu)
		}
		n, err := source.Read(frame[:mtu])
		if err != nil || n <= 0 {
			return
		}
		proto := header.IPv4ProtocolNumber
		switch {
		case n >= header.IPv4MinimumSize && header.IPVersion(frame) == header.IPv4Version:
		case n >= header.IPv6MinimumSize && header.IPVersion(frame) == header.IPv6Version:
			proto = header.IPv6ProtocolNumber
		default:
			continue
		}
		if memory != nil {
			if _, err := memory.Write(frame[:n]); err != nil {
				return
			}
			continue
		}
		pkt := stack.NewPacketBuffer(stack.PacketBufferOptions{Payload: buffer.MakeWithData(frame[:n])})
		link.InjectInbound(proto, pkt)
		pkt.DecRef()
	}
}
