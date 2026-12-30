// Compiled inside the pinned fork's test package, never into the app.
package monitoring

import (
	"testing"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/adapter/htest"
	"github.com/sagernet/sing-box/option"
)

func TestHarmonyPassiveMonitor(t *testing.T) {
	const member = "fixture"
	m := newTestMonitor(t, nil, option.MonitoringOptions{URLs: []string{":disabled"}}, &fakeOutbound{tag: member})
	for _, stage := range []adapter.StartStage{adapter.StartStateInitialize, adapter.StartStatePostStart} {
		if err := htest.Start(m, stage); err != nil {
			t.Fatal(err)
		}
	}
	if m.getState(member) == nil || m.started || m.workersRunning.Load() {
		t.Fatal("expected registry without a second monitor")
	}
	if m.enqueueTask(&testTask{outboundTag: member, priority: true}) ||
		m.enqueueTask(&testTask{outboundTag: member, cycleID: 1}) {
		t.Fatal("passive monitor accepted a test")
	}
	for _, urls := range [][]string{nil, {"http://127.0.0.1:9"}, {":disabled", "http://127.0.0.1:9"}} {
		regular := newTestMonitor(t, nil, option.MonitoringOptions{URLs: urls})
		if regular.harmonyPassive {
			t.Fatalf("ordinary upstream configuration disabled: %q", urls)
		}
	}
}
