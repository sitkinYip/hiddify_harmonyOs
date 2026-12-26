package main

/*
#cgo LDFLAGS: -lnet_connection
#include <arpa/inet.h>
#include <netdb.h>
#include <stdlib.h>
#include <network/netmanager/net_connection.h>

// Use the network selected by Network Kit for each fresh lookup. Never
// silently substitute netId 0, which could resolve through our own tunnel.
static int physicalLookup(char *host, int family, char *out, int capacity) {
    NetConn_NetHandle handle = {0};
    if (OH_NetConn_GetDefaultNet(&handle) != 0 || handle.netId <= 0) return -1;
    struct addrinfo hints = {0};
    hints.ai_family = family;
    hints.ai_socktype = SOCK_STREAM;
    struct addrinfo *res = NULL;
    if (OH_NetConn_GetAddrInfo(host, NULL, &hints, &res, handle.netId) != 0 || !res) return -1;
    int count = 0;
    for (struct addrinfo *it = res; it && count < capacity; it = it->ai_next) {
        if (it->ai_family != family || !it->ai_addr) continue;
        const void *address = family == AF_INET
            ? (const void *)&((struct sockaddr_in *)it->ai_addr)->sin_addr
            : (const void *)&((struct sockaddr_in6 *)it->ai_addr)->sin6_addr;
        if (inet_ntop(family, address, out + count * INET6_ADDRSTRLEN, INET6_ADDRSTRLEN)) ++count;
    }
    OH_NetConn_FreeDnsResult(res);
    return count;
}
*/
import "C"

import (
	"context"
	"errors"
	"net/netip"
	"strings"
	"sync/atomic"
	"unsafe"

	mdns "github.com/miekg/dns"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/dns"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/service"
)

type bootstrap struct {
	dns.TransportAdapter
	stats    *traffic
	revision atomic.Uint64
}

func newBootstrap(ctx context.Context, _ log.ContextLogger, tag string, _ option.LocalDNSServerOptions) (adapter.DNSTransport, error) {
	stats, _ := service.FromContext[adapter.DialObserver](ctx).(*traffic)
	return &bootstrap{TransportAdapter: dns.NewTransportAdapter("local", tag, nil), stats: stats}, nil
}
func (*bootstrap) Start(adapter.StartStage, *adapter.Scope) error { return nil }
func (b *bootstrap) Reset()                                       { b.revision.Add(1) }
func (b *bootstrap) ExchangeAsync(ctx context.Context, msg *mdns.Msg, callback func(*mdns.Msg, error)) {
	go func() { callback(b.Exchange(ctx, msg)) }()
}
func (b *bootstrap) Exchange(ctx context.Context, msg *mdns.Msg) (*mdns.Msg, error) {
	revision := b.revision.Load()
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if len(msg.Question) != 1 {
		return nil, errors.ErrUnsupported
	}
	q := msg.Question[0]
	family := C.int(C.AF_INET)
	switch q.Qtype {
	case mdns.TypeAAAA:
		family = C.AF_INET6
	case mdns.TypeA:
	default:
		return nil, errors.ErrUnsupported
	}
	host := C.CString(strings.TrimSuffix(q.Name, "."))
	defer C.free(unsafe.Pointer(host))
	var out [16][C.INET6_ADDRSTRLEN]C.char
	if b.stats != nil {
		b.stats.bootstrap.Add(1)
	}
	n := int(C.physicalLookup(host, family, &out[0][0], C.int(len(out))))
	// A synchronous Network Kit call may return after its physical network
	// has gone away. Never put that answer back into the freshly cleared cache.
	if b.revision.Load() != revision {
		return nil, context.Canceled
	}
	if n < 0 {
		if b.stats != nil {
			b.stats.bootstrapFailed.Add(1)
			b.stats.lastError.Store(2)
		}
		return nil, errors.New("physical DNS lookup failed")
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	var addresses []netip.Addr
	for i := 0; i < n; i++ {
		if ip, err := netip.ParseAddr(C.GoString(&out[i][0])); err == nil {
			addresses = append(addresses, ip)
		}
	}
	return dns.FixedResponse(msg.Id, q, addresses, 60), nil
}
