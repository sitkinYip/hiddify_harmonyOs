package tun

import (
	"net"
	"syscall"

	"github.com/sagernet/sing/common/control"
)

// Only an app-owned TUN implements this hook. The listen config belongs
// to the TCP forwarders alone, including any listener recreated later.
func bindHarmonyListener(cfg *net.ListenConfig, device Tun) {
	binder, ok := device.(interface{ BindVPNListener(int) })
	if !ok {
		return
	}
	cfg.Control = control.Append(cfg.Control, func(_, _ string, conn syscall.RawConn) error {
		return conn.Control(func(fd uintptr) { binder.BindVPNListener(int(fd)) })
	})
}
