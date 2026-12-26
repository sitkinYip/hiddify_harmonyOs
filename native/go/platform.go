package main

import (
	"context"
	"errors"
	"net/netip"
	"sync"

	"github.com/sagernet/gvisor/pkg/buffer"
	"github.com/sagernet/gvisor/pkg/tcpip/header"
	"github.com/sagernet/gvisor/pkg/tcpip/link/channel"
	"github.com/sagernet/gvisor/pkg/tcpip/stack"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/logger"
	"golang.org/x/sys/unix"
)

// The extension owns the original descriptor. The gVisor link endpoint uses
// raw IPv4/IPv6 packets without Linux-specific TUNGETIFF or netlink configuration.
type platform struct {
	input, output int
	stats         *traffic
	addresses     []netip.Addr
}

type vpnTun struct {
	mu     sync.Mutex
	fd     int
	output int
	wake   [2]int
	link   *channel.Endpoint
	wg     sync.WaitGroup
	once   sync.Once
	stats  *traffic
}

var _ tun.GVisorTun = (*vpnTun)(nil)

func (p *platform) OpenInterface(opts *tun.Options, _ option.TunPlatformOptions) (tun.Tun, error) {
	copyFD, err := unix.FcntlInt(uintptr(p.input), unix.F_DUPFD_CLOEXEC, 3)
	if err != nil {
		return nil, err
	}
	if err := unix.SetNonblock(copyFD, true); err != nil {
		_ = unix.Close(copyFD)
		return nil, err
	}
	p.addresses = nil
	for _, prefix := range append(opts.Inet4Address, opts.Inet6Address...) {
		p.addresses = append(p.addresses, prefix.Addr())
	}
	t := &vpnTun{fd: copyFD, output: copyFD, link: channel.New(32, opts.MTU, ""), stats: p.stats}
	if err := unix.Pipe2(t.wake[:], unix.O_CLOEXEC|unix.O_NONBLOCK); err != nil {
		_ = unix.Close(copyFD)
		return nil, err
	}
	if p.output != p.input {
		t.output, err = unix.FcntlInt(uintptr(p.output), unix.F_DUPFD_CLOEXEC, 3)
		if err != nil {
			_ = t.Close()
			return nil, err
		}
	}
	t.link.AddNotify(t)
	return t, nil
}

func (t *vpnTun) NewEndpoint() (stack.LinkEndpoint, stack.NICOptions, error) {
	return t.link, stack.NICOptions{}, nil
}

func (t *vpnTun) WritePacket(packet *stack.PacketBuffer) (int, error) {
	view := packet.ToView()
	defer view.Release()
	return t.Write(view.AsSlice())
}

func (t *vpnTun) WriteNotify() {
	for packet := t.link.Read(); packet != nil; packet = t.link.Read() {
		_, _ = t.WritePacket(packet)
		packet.DecRef()
	}
}

func (t *vpnTun) Read(b []byte) (int, error) { return unix.Read(t.fd, b) }
func (t *vpnTun) Write(b []byte) (int, error) {
	t.mu.Lock()
	defer t.mu.Unlock()
	n, err := unix.Write(t.output, b)
	if n > 0 && t.stats != nil {
		t.stats.down.Add(uint64(n))
		if n == len(b) && err == nil {
			t.stats.recordReply(b)
		}
	}
	return n, err
}
func (t *vpnTun) Start() error {
	t.wg.Add(1)
	go t.receive()
	return nil
}

func (t *vpnTun) receive() {
	defer t.wg.Done()
	defer t.stats.readerStopped.Store(true)
	poll := []unix.PollFd{
		{Fd: int32(t.fd), Events: unix.POLLIN},
		{Fd: int32(t.wake[0]), Events: unix.POLLIN},
	}
	for {
		_, err := unix.Poll(poll, -1)
		if err == unix.EINTR {
			continue
		}
		if err != nil || poll[1].Revents != 0 || poll[0].Revents&unix.POLLIN == 0 {
			return
		}
		frame := make([]byte, t.link.MTU())
		n, err := t.Read(frame)
		if err == unix.EAGAIN || err == unix.EINTR {
			continue
		}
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
		if t.stats != nil {
			t.stats.up.Add(uint64(n))
		}
		pkt := stack.NewPacketBuffer(stack.PacketBufferOptions{Payload: buffer.MakeWithData(frame[:n])})
		t.link.InjectInbound(proto, pkt)
		pkt.DecRef()
	}
}
func (*vpnTun) Name() (string, error)           { return "hdy0", nil }
func (*vpnTun) UpdateOptions(tun.Options) error { return errors.ErrUnsupported }

func (t *vpnTun) Close() error {
	var err error
	t.once.Do(func() {
		_ = unix.Close(t.wake[1])
		t.wg.Wait()
		t.link.Close()
		t.mu.Lock()
		defer t.mu.Unlock()
		err = errors.Join(unix.Close(t.wake[0]), unix.Close(t.fd))
		if t.output != t.fd && t.output >= 0 {
			err = errors.Join(err, unix.Close(t.output))
		}
		t.output = -1
		t.fd = -1
	})
	return err
}

// The extension protects the whole VPN process before starting the engine.
// No Linux interface monitoring or route management runs in this sandbox.
func (*platform) Initialize(adapter.NetworkManager) error                                 { return nil }
func (*platform) UsePlatformInterface() bool                                              { return true }
func (*platform) ProcessPlatformOptions(option.TunPlatformOptions) error                  { return nil }
func (*platform) UsePlatformDefaultInterfaceMonitor() bool                                { return true }
func (*platform) CreateDefaultInterfaceMonitor(logger.Logger) tun.DefaultInterfaceMonitor { return nil }
func (*platform) UsePlatformNetworkInterfaces() bool                                      { return true }
func (*platform) NetworkInterfaces() ([]adapter.NetworkInterface, error)                  { return nil, nil }
func (p *platform) MyInterfaceAddress() []netip.Addr                                      { return p.addresses }
func (*platform) UsePlatformAutoDetectInterfaceControl() bool                             { return false }
func (*platform) AutoDetectInterfaceControl(int) error                                    { return errors.ErrUnsupported }
func (*platform) UnderNetworkExtension() bool                                             { return false }
func (*platform) UnderAppStore() bool                                                     { return false }
func (*platform) NetworkExtensionIncludeAllNetworks() bool                                { return false }
func (*platform) ClearDNSCache()                                                          {}
func (*platform) RequestPermissionForWIFIState() error                                    { return errors.ErrUnsupported }
func (*platform) ReadWIFIState(context.Context) adapter.WIFIState                         { return adapter.WIFIState{} }
func (*platform) SystemCertificates() []string                                            { return nil }
func (*platform) UsePlatformConnectionOwnerFinder() bool                                  { return false }
func (*platform) FindConnectionOwner(*adapter.FindConnectionOwnerRequest) (*adapter.ConnectionOwner, error) {
	return nil, errors.ErrUnsupported
}
func (*platform) UsePlatformWIFIMonitor() bool                 { return false }
func (*platform) UsePlatformNotification() bool                { return false }
func (*platform) SendNotification(*adapter.Notification) error { return errors.ErrUnsupported }
func (*platform) CancelNotification(string, int32) error       { return errors.ErrUnsupported }
func (*platform) UsePlatformNeighborResolver() bool            { return false }
func (*platform) StartNeighborMonitor(adapter.NeighborUpdateListener) error {
	return errors.ErrUnsupported
}
func (*platform) CloseNeighborMonitor(adapter.NeighborUpdateListener) error { return nil }
func (*platform) UsePlatformShell() bool                                    { return false }
func (*platform) CheckPlatformShell() error                                 { return errors.ErrUnsupported }
func (*platform) OpenShellSession(*adapter.PlatformUser, string, []string, string, int32, int32) (adapter.ShellSession, error) {
	return nil, errors.ErrUnsupported
}
func (*platform) LookupUser(string) (*adapter.PlatformUser, error) { return nil, errors.ErrUnsupported }
func (*platform) LookupSFTPServer() (string, error)                { return "", errors.ErrUnsupported }
func (*platform) ReadSystemSSHHostKey() ([]byte, error)            { return nil, errors.ErrUnsupported }
func (*platform) TailscaleHostname() string                        { return "" }
func (*platform) UsePlatformBridge() bool                          { return false }
func (*platform) CreateBridge(adapter.BridgeOptions) (adapter.BridgeSession, error) {
	return nil, errors.ErrUnsupported
}
func (*platform) UsePlatformAutoRedirect() bool { return false }
func (*platform) CreateAutoRedirect(adapter.AutoRedirectOptions) (adapter.AutoRedirectSession, error) {
	return nil, errors.ErrUnsupported
}
