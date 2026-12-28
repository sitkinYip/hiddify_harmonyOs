// Compiled in the pinned sing-box route package by Test-Loopback.ps1.
package route

import (
	"runtime"
	"sync"
	"testing"
	"time"
	"weak"

	"github.com/sagernet/sing-box/adapter"
)

// A completed flow must be collectible before the six-second silence
// deadline. Check reachability, not working-set size or the Go allocator's
// decision to retain pages for the next request.
func TestHarmonyAnswerWatchReleasesFlows(t *testing.T) {
	const count = 4096
	refs := make([]weak.Pointer[adapter.InboundContext], count)
	manager := &ConnectionManager{}
	for i := range refs {
		w := &hAnswerWatch{m: manager, metadata: &adapter.InboundContext{Domain: "example.invalid"}}
		refs[i] = weak.Make(w.metadata)
		switch i % 4 {
		case 0:
			w.wrote(1)
			w.read(1)
		case 1:
			w.wrote(1)
			w.downloadEnded(nil, false)
		case 2:
			w.read(1)
			w.wrote(1)
		case 3:
			var group sync.WaitGroup
			group.Go(func() { w.wrote(1) })
			group.Go(func() { w.downloadEnded(nil, true) })
			group.Wait()
		}
	}
	// A WaitGroup can wake its waiter just before the last goroutine
	// unwinds. Allow it to return, well within the silence deadline.
	deadline := time.Now().Add(hAnswerWait / 6)
	for {
		runtime.GC()
		retained := 0
		for _, ref := range refs {
			if ref.Value() != nil {
				retained++
			}
		}
		if retained == 0 {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("%d/%d completed flows still held by answer timers", retained, count)
		}
		time.Sleep(10 * time.Millisecond)
	}
}
