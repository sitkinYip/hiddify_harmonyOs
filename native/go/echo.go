package main

import (
	"context"
	"errors"
	"io"
	"net"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/adapter/outbound"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
)

type echoOutbound struct{ outbound.Adapter }

func newEcho(_ context.Context, _ adapter.Router, _ log.ContextLogger, tag string, _ option.StubOptions) (adapter.Outbound, error) {
	return &echoOutbound{outbound.NewAdapter("hdy-echo", tag, []string{N.NetworkUDP}, nil)}, nil
}

// Each connected test flow has one private echo peer. The engine cannot dial a
// remote socket even if the routing rules change inadvertently.
func (*echoOutbound) DialContext(_ context.Context, network string, destination M.Socksaddr) (net.Conn, error) {
	if network != N.NetworkUDP || destination.Addr != testIP || destination.Port != 39091 {
		return nil, errors.ErrUnsupported
	}
	local, peer := net.Pipe()
	go func() {
		defer peer.Close()
		_, _ = io.Copy(peer, peer)
	}()
	return &echoConn{local, destination.UDPAddr()}, nil
}

func (*echoOutbound) ListenPacket(context.Context, M.Socksaddr) (net.PacketConn, error) {
	return nil, errors.ErrUnsupported
}

type echoConn struct {
	net.Conn
	remote net.Addr
}

func (c *echoConn) RemoteAddr() net.Addr { return c.remote }
