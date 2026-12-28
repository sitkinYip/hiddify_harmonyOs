// Optional, isolated GC and goroutine trend run. Uses the same virtual
// gVisor TUN, local TLS endpoint and HTTP relay as the other host checks.
package main

import (
	"crypto/x509"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"runtime"
	"strings"
	"time"
)

func memoryRun() error {
	target := httptest.NewTLSServer(http.HandlerFunc(testHTTP))
	defer target.Close()
	roots := x509.NewCertPool()
	roots.AddCert(target.Certificate())
	x509.SetFallbackRoots(roots)
	relay, err := localProxy(strings.TrimPrefix(target.URL, "https://"), 'M', 0)
	if err != nil {
		return err
	}
	defer relay.Close()
	dir, err := os.MkdirTemp("", "hdy-test-memory-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	opts := fmt.Sprintf(`{"concurrency":4,"testUrl":"%s/generate_204","timeoutMs":2000}`, target.URL)
	var nodes []string
	for i := range 8 {
		nodes = append(nodes, fmt.Sprintf(`{"type":"http","tag":"JP-%d","server":"127.0.0.1","server_port":%d}`, i, relay.Addr().(*net.TCPAddr).Port))
	}
	profile := `{"outbounds":[` + strings.Join(nodes, ",") + `]}`
	sample := func(phase string, n int) {
		// Drain temporary goroutines, then allow pooled objects to age out.
		time.Sleep(180 * time.Millisecond)
		runtime.GC()
		time.Sleep(40 * time.Millisecond)
		runtime.GC()
		m := memoryCounters()
		fmt.Fprintf(output, "%s %3d live=%d KiB objects=%d KiB mapped=%d KiB goroutines=%d GC=%d\n",
			phase, n, m.Live, m.Objects, m.Mapped, m.Routines, m.GC)
	}
	sample("idle", 0)
	for i := 1; i <= 100; i++ {
		s, code := openWithSettings(1, profile, autoTag, dir, opts)
		if code != ok {
			return fmt.Errorf("start %d failed: %d", i, code)
		}
		active = s
		rounds := 0
		if i == 1 {
			rounds = 200
		}
		err = memoryProbes(s, rounds, sample)
		active = nil
		closeErr := s.close()
		if err != nil {
			return err
		}
		if closeErr != nil {
			return closeErr
		}
		if i == 1 || i%20 == 0 {
			sample("closed", i)
		}
	}
	return nil
}

func memoryProbes(s *session, rounds int, sample func(string, int)) error {
	for n := 0; n <= rounds; n++ {
		if n > 0 {
			s.nodes.mu.Lock()
			s.nodes.probeReadyLocked(triggerSchedule)
			s.nodes.mu.Unlock()
		}
		st, err := awaitResults()
		if err != nil {
			return err
		}
		if st.Active < 0 || st.Active >= len(st.Delays) || st.Delays[st.Active] <= 0 {
			return fmt.Errorf("local probe %d did not select a working node", n)
		}
		if rounds > 0 && n%40 == 0 {
			sample("probe", n)
		}
	}
	return nil
}
