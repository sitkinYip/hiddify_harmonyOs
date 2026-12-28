package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/binary"
	"encoding/json"
	"errors"
	"io"
	"net"
	"strings"
	"sync/atomic"
	"syscall"
	"time"
)

// IP byte counts include headers, delivery attempts and DNS. Only sing-box's
// first-answer notification is evidence of a TCP answer via the outbound.
type traffic struct {
	nextMemorySample atomic.Int64
	regionHint       func() (uint64, uint64)
	health           atomic.Pointer[nodeHealth]
	natCounters
	totals                       func() (int64, int64)
	readerStopped                atomic.Bool
	up, down, answered           atomic.Uint64
	failures, lookups, lastError atomic.Uint64
	bootstrap, bootstrapFailed   atomic.Uint64
	replies                      [1024]atomic.Uint64
}

var currentTraffic atomic.Pointer[traffic]

// Keep one bit per local port per session. A bit means that the TUN
// accepted a TCP payload from port 443. Do not retain IPs or packet data.
func (t *traffic) recordReply(packet []byte) {
	proto, tcp := transportData(packet)
	if proto != 6 || len(tcp) < 20 {
		return
	}
	hlen := int(tcp[12]>>4) * 4
	if hlen < 20 || hlen >= len(tcp) || binary.BigEndian.Uint16(tcp[:2]) != 443 || tcp[13]&0x06 != 0 {
		return // exclude SYN, RST and payload-free ACKs
	}
	port := binary.BigEndian.Uint16(tcp[2:4])
	t.replies[port/64].Or(1 << (port % 64))
}

func (t *traffic) hasReply(port int) bool {
	return t != nil && port > 0 && port <= 65535 && t.replies[port/64].Load()&(1<<(port%64)) != 0
}

func (t *traffic) ObserveDial(tag, host string, err error) {
	t.observeHealth(tag, host, err, false)
	if tag != selectedTag && !strings.HasPrefix(tag, proxyPrefix) && !strings.HasPrefix(tag, chainMemberPrefix) {
		return
	}
	if err == nil {
		t.answered.Add(1)
		return
	}
	t.failures.Add(1)
	t.lastError.Store(errorCode(err, false))
}

// The upstream callback reports only failed queries via a DNS detour.
func (t *traffic) ObserveLookupFailure(tag, host string, err error) {
	t.observeHealth(tag, host, err, true)
	t.lookups.Add(1)
	t.lastError.Store(errorCode(err, true))
}

// Keep only a category for status. The separate health observer uses
// transient destinations internally; neither names nor errors are exported.
func errorCode(err error, lookup bool) uint64 {
	if err != nil {
		var verify *tls.CertificateVerificationError
		var unknown x509.UnknownAuthorityError
		var invalid x509.CertificateInvalidError
		var hostname x509.HostnameError
		var timeout net.Error
		var dnsErr *net.DNSError
		switch {
		case errors.Is(err, context.DeadlineExceeded), errors.As(err, &timeout) && timeout.Timeout():
			return 1
		case errors.As(err, &verify), errors.As(err, &unknown), errors.As(err, &invalid),
			errors.As(err, &hostname), strings.Contains(err.Error(), "x509:"):
			return 3
		case errors.Is(err, syscall.ECONNREFUSED):
			return 5
		case errors.Is(err, syscall.ENETUNREACH), errors.Is(err, syscall.EHOSTUNREACH):
			return 6
		case errors.Is(err, io.EOF), err.Error() == "closed before any answer", strings.HasPrefix(err.Error(), "no answer in "):
			return 7
		case errors.As(err, &dnsErr):
			return 2
		}
	}
	if lookup {
		return 2
	}
	return 4
}

var memoryEpoch = time.Now()

func (t *traffic) sampleMemory(values map[string]uint64, now int64) {
	next := t.nextMemorySample.Load()
	if now < next || !t.nextMemorySample.CompareAndSwap(next, now+60) {
		return
	}
	m := memoryCounters()
	values["live"], values["objects"], values["free"] = m.Live, m.Objects, m.Free
	values["mapped"], values["gc"], values["routines"] = m.Mapped, m.GC, m.Routines
}

func snapshot() string {
	s := currentTraffic.Load()
	var stopped uint64
	if s == nil {
		stopped = 1
		s = new(traffic)
	} else if s.readerStopped.Load() {
		stopped = 1
	}
	up, down := s.up.Load(), s.down.Load()
	if s.totals != nil {
		sent, received := s.totals()
		up, down = uint64(max(0, sent)), uint64(max(0, received))
	}
	var member, country uint64
	if s.regionHint != nil {
		member, country = s.regionHint()
	}
	values := map[string]uint64{
		"autoMember": member, "autoCountry": country,
		"stopped": stopped,
		"up":      up, "down": down, "answered": s.answered.Load(),
		"failures": s.failures.Load(), "lookups": s.lookups.Load(), "lastError": s.lastError.Load(),
		"bootstrap": s.bootstrap.Load(), "bootstrapFailed": s.bootstrapFailed.Load(),
		"natFound": s.natFound.Load(), "natBind": s.natBind.Load(), "natBindFail": s.natBindFail.Load(),
		"natSyn": s.natSyn.Load(), "natWrite": s.natWrite.Load(), "natAck": s.natAck.Load(),
		"natBack": s.natBack.Load(), "natRst": s.natRst.Load(),
		"dnsReq": s.dnsReq.Load(), "dnsReply": s.dnsReply.Load(),
	}
	if stopped == 0 {
		s.sampleMemory(values, int64(time.Since(memoryEpoch)/time.Second))
	}
	data, _ := json.Marshal(values)
	return string(data)
}
