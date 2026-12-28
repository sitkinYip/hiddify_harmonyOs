package main

import (
	"bytes"
	"fmt"
	"os"
	"strings"
	"time"

	"github.com/sagernet/sing-box/option"
)

func testPathJournal() error {
	c := newController(settings{TestURL: "https://example.com/private-fixture"}, 2)
	c.engine = &proxySet{journal: &logWriter{paths: make(chan pathRecord, 1)}}
	c.logPathLocked(-1, "start", 0)
	c.logPathLocked(256, "start", 0)
	c.logPathLocked(1, "private-fixture", 0)
	c.logPathLocked(1, "retry", -time.Nanosecond)
	c.logPathLocked(1, "retained", 1<<32*time.Millisecond)
	if len(c.engine.journal.paths) != 0 {
		return fmt.Errorf("accepted invalid path event")
	}
	c.logPathLocked(5, "start", 0)
	c.logPathLocked(5, "retry", time.Second) // full queue must never block the controller
	raw := c.engine.journal.encodePath(nil, <-c.engine.journal.paths)
	if len(raw) != recordBytes || pathMessage(raw) != "主组 · 持续断流 · 开始复核" {
		return fmt.Errorf("unexpected path record")
	}
	for _, offset := range []int{8, 9, 10, 11} {
		corrupt := bytes.Clone(raw)
		corrupt[offset] = 255
		if pathMessage(corrupt) != "" {
			return fmt.Errorf("accepted corrupt path event at offset %d", offset)
		}
	}
	events, restore := watchSwitches(c)
	c.logPathLocked(5, "retained", time.Second)
	restore()
	if len(events) != 0 {
		return fmt.Errorf("counted a path check as a switch")
	}

	dir, err := os.MkdirTemp("", "hdy-path-log-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	if err := os.Mkdir(logPath(dir), 0700); err != nil {
		return err
	}
	w := startJournal(dir, &option.Options{})
	if w == nil {
		return fmt.Errorf("path journal unavailable")
	}
	c.engine.journal = w
	c.logPathLocked(0, "start", 0)
	c.logPathLocked(1, "retry", 100*time.Millisecond)
	c.logPathLocked(2, "retained", 730*time.Millisecond)
	c.logPathLocked(3, "switched", 1234*time.Millisecond)
	c.logPathLocked(4, "unavailable", 70*time.Second)
	c.logPathLocked(5, "pinned", time.Second)
	c.engine.secondary = true
	c.logPathLocked(5, "balanced", time.Second)
	w.stop() // must drain the queue even before the first periodic flush

	want := []string{
		"第二组 · 持续断流 · 保持负载均衡 · 1000 ms",
		"主组 · 持续断流 · 保留手动选择 · 1000 ms",
		"主组 · 网络重新验证 · 未测通 · 70000 ms",
		"主组 · 链路变化 · 已切换线路 · 1234 ms",
		"主组 · 同网重连 · 保留原线路 · 730 ms",
		"主组 · 网络切换 · 重试原线路 · 100 ms",
		"主组 · 网络切换 · 开始复核",
	}
	for _, row := range readSegment(logPath(dir), 0, 0, 1000) {
		if !strings.HasPrefix(row.Message, "主组 · ") && !strings.HasPrefix(row.Message, "第二组 · ") {
			continue
		}
		if len(want) == 0 || row.Level != 2 || row.Source != 0 || row.Message != want[0] {
			return fmt.Errorf("unexpected path journal row %q", row.Message)
		}
		want = want[1:]
	}
	if len(want) != 0 {
		return fmt.Errorf("missing %d path journal events", len(want))
	}
	fmt.Fprintln(output, "Path journal: redaction, switch isolation, queue limits and shutdown flush passed")
	return nil
}
