package main

import (
	"context"
	"testing"
	"time"

	"github.com/v7lthronyx1/filternet/pkg/filternet"
)

func TestReportLifecycle(t *testing.T) {
	var reports reportQueue
	const first = "00000000-0000-4000-8000-000000000001"
	const second = "00000000-0000-4000-8000-000000000002"
	ready, exited := make(chan filternet.Options, 1), make(chan struct{})
	runner := func(ctx context.Context, o filternet.Options) (*filternet.Report, error) {
		o.OnProgress(filternet.Progress{Stage: "probes", Percent: 35})
		ready <- o
		<-ctx.Done()
		close(exited)
		return &filternet.Report{}, nil
	}
	if reports.start(first, "../", "", runner) || !reports.start(first, "global", "", runner) || reports.start(second, "cn", "", runner) {
		t.Fatal("unexpected admission")
	}
	select {
	case o := <-ready:
		if !o.RedactIP || o.Quick || o.Region != "global" {
			t.Fatal("bad options")
		}
	case <-time.After(2 * time.Second):
		t.Fatal("no progress")
	}
	if _, err := reports.take(second, true); err == nil {
		t.Fatal("stale handle accepted")
	}
	if p, err := reports.take(first, false); err != nil || p.Stage != "probes" || p.Percent != 35 {
		t.Fatal("progress lost")
	}
	reports.take(first, true)
	select {
	case <-exited:
	case <-time.After(2 * time.Second):
		t.Fatal("runner not cancelled")
	}
	if _, err := reports.take(first, false); err == nil {
		t.Fatal("partial report returned")
	}
	if !reports.start(second, "cn", "", func(context.Context, filternet.Options) (*filternet.Report, error) {
		return &filternet.Report{Lang: "en", Redacted: true}, nil
	}) {
		t.Fatal("new run blocked")
	}
	for i := 0; i < 200; i++ {
		p, err := reports.take(second, false)
		if err != nil || p.Stage == "failed" {
			t.Fatalf("render failed %v", err)
		}
		if p.Stage == "done" {
			if p.Percent != 100 || len(p.HTML) == 0 {
				t.Fatal("empty report")
			}
			if _, err := reports.take(second, false); err == nil {
				t.Fatal("report retained")
			}
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("report timed out")
}
