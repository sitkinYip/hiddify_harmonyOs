// Build in the pinned hiddify-core module, using its local replacements.
package main

import (
	"context"
	"sync"

	"github.com/hiddify/hiddify-core/v2/config"
	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/adapter/outbound"
	"github.com/sagernet/sing-box/daemon"
	"github.com/sagernet/sing-box/experimental/libbox"
	"github.com/sagernet/sing/service"
)

// Only the ArkTS test route can reach the in-process echo. No default
// route, system DNS changes, remote endpoints or user-supplied configuration.
const profile = `{
  "log": {"disabled": true},
  "inbounds": [{
    "type": "tun", "tag": "vpn", "interface_name": "hdy0",
    "address": ["198.18.0.1/30"], "mtu": 1500, "stack": "gvisor",
    "dns_mode": "disabled", "auto_route": false
  }],
  "outbounds": [{"type":"hdy-echo", "tag":"echo"}],
  "route": {"rules": [
    {"network": "udp", "ip_cidr": ["198.18.0.2/32"], "port": 39091,
     "action": "route", "outbound": "echo", "udp_connect": true},
    {"action": "reject", "method": "drop"}
  ]}
}`

const (
	ok                = 0
	alreadyStarted    = 1
	invalidDescriptor = 2
	echoFailed        = 3
	parseFailed       = 4
	createFailed      = 5
	startFailed       = 6
	stopFailed        = 7
	testSocketFailed  = 8
	testWriteFailed   = 9
	testTimeout       = 10
	testMismatch      = 11
	internalFailure   = 12
	checkPassed       = 42
	noNodes           = 13
	missingNode       = 14
	buildFailed       = 15
	badDirectory      = 16
	selectorFailed    = 17
	tooLarge          = 18
	notConnected      = 19
	badRequest        = 20
	unreachable       = 21
	cancelled         = 22
	busy              = 23
	badChain          = 26
	chainLoop         = 27
	consentRequired   = 28
	unsupportedMode   = 29
	regionUnavailable = 31
)

type session struct {
	resetBudget   func()
	journal       *logWriter
	directCheck   checkJob
	inspection    inspectionState
	hopInspection inspectionState
	cancel        context.CancelFunc
	releaseRules  context.CancelFunc
	releaseTunnel func()
	engine        *box.Box
	running       *daemon.StartedService
	stats         *traffic
	proxies       *proxySet
	nodes         *controller
}

func (s *session) close() error {
	if s.resetBudget != nil {
		defer s.resetBudget()
	}
	if s.journal != nil {
		defer s.journal.stop()
	}
	s.directCheck.stop()
	s.inspection.close()
	s.hopInspection.close()
	if s.releaseTunnel != nil {
		defer s.releaseTunnel()
	}
	if s.releaseRules != nil {
		defer s.releaseRules()
	}
	if s.nodes != nil {
		s.nodes.shutdown()
	}
	if s.proxies != nil && s.proxies.chain != nil {
		s.proxies.chain.shutdown()
	}
	if s.running != nil {
		// Stop the service and then its observer goroutines.
		defer s.cancel()
		defer s.running.Close()
		return s.running.CloseService()
	}
	s.cancel()
	var err error
	if s.engine != nil {
		err = s.engine.Close()
	}
	return err
}

func openSession(input, output int) (*session, int) {
	if input < 0 || output < 0 {
		return nil, invalidDescriptor
	}
	ctx, cancel := context.WithCancel(libbox.BaseContext(nil))
	s := &session{cancel: cancel, stats: &traffic{}}
	started := false
	defer func() {
		if !started {
			_ = s.close()
		}
	}()
	ctx = service.ContextWith[adapter.PlatformInterface](ctx, &platform{input: input, output: output, stats: s.stats})
	registry, okRegistry := service.FromContext[adapter.OutboundRegistry](ctx).(*outbound.Registry)
	if !okRegistry {
		return nil, echoFailed
	}
	outbound.Register(registry, "hdy-echo", newEcho)
	cfg, err := config.ReadSingOptions(ctx, &config.ReadOptions{Content: profile})
	if err != nil {
		return nil, parseFailed
	}
	instance, err := box.New(box.Options{Context: ctx, Options: *cfg})
	if err != nil {
		return nil, createFailed
	}
	// Box.Start tears down its scope (including the TUN copy) on error.
	if err := instance.Start(); err != nil {
		return nil, startFailed
	}
	s.engine = instance
	started = true
	return s, ok
}

// Serialize lifecycle calls. The UI and extension each load their own process
// image. A diagnostic uses a private session and never touches the live TUN.
var lifecycle sync.Mutex
var active *session

func guarded(action func() int) (code int) {
	lifecycle.Lock()
	defer lifecycle.Unlock()
	defer func() {
		if recover() != nil {
			code = internalFailure
		}
	}()
	return action()
}

func start(fd int) int {
	if active != nil {
		return alreadyStarted
	}
	s, code := openSession(fd, fd)
	active = s
	if code == ok {
		currentTraffic.Store(s.stats)
	}
	return code
}

func stop() int {
	cancelOffline()
	if active != nil {
		s := active
		active = nil
		currentTraffic.Store(nil)
		if err := s.close(); err != nil {
			return stopFailed
		}
	}
	return ok
}
