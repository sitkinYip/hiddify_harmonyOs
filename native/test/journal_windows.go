package main

import (
	"archive/zip"
	"bytes"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"time"

	"github.com/hiddify/hiddify-core/v2/hcore"
	"github.com/sagernet/sing-box/option"
)

func testJournal() error {
	for _, sample := range []struct{ line, area, reason string }{
		{"router: watch rule-set files: permission denied", "rule-set", "permission denied"},
		{"monitoring result private-dns: failed: timeout", "urltest", "timeout"},
		{"monitoring result private-dns: failed: unspecified", "urltest", "failed"},
		{"monitoring result private-dns: 52 ms", "urltest", "ping"},
		{"router: permission denied", "router", "permission denied"},
	} {
		area, reason := classifyLine(sample.line)
		if areaHints[area] != sample.area || reasonHints[reason] != sample.reason {
			return fmt.Errorf("incorrect journal classification: %d / %d", area, reason)
		}
	}
	dir, err := os.MkdirTemp("", "hdy-log-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	q := request{Op: "logOpen", Dir: dir, Index: 3}
	first := journalCommand(q)
	if first.Journal == nil || !first.Journal.Prompt {
		return fmt.Errorf("missing exit offer")
	}
	q.Index = 2
	if journalCommand(q).Journal.Prompt {
		return fmt.Errorf("duplicate exit offer")
	}
	last := time.Now().Add(-time.Hour).UnixMilli()
	resource := request{Op: "logOpen", Dir: dir, Index: 7,
		Settings: fmt.Sprintf(`{"previous":7,"previousAt":%d,"previousKind":1,"exitMsg":"private-fixture"}`, last)}
	history := journalCommand(resource).Journal
	if !history.Prompt || history.Settings.PreviousAt != last || history.Settings.PreviousKind != 1 || journalCommand(resource).Journal.Prompt {
		return fmt.Errorf("incorrect historical exit time, classification or re-prompt")
	}
	previous := history.Settings
	previous.noteExit(11, resource.Settings, time.Now())
	if previous.Previous != 11 || previous.PreviousAt != 0 || previous.PreviousKind != 0 {
		return fmt.Errorf("main process exit confused with VPN exit")
	}
	invalid := request{Op: "logOpen", Dir: dir, Index: 7,
		Settings: `{"previous":7,"previousAt":9999999999999,"previousKind":999}`}
	if p := journalCommand(invalid).Journal.Settings; p.PreviousAt != 0 || p.PreviousKind != 0 {
		return fmt.Errorf("invalid exit metadata accepted")
	}
	journalCommand(resource)
	if p := journalCommand(request{Op: "logDismiss", Dir: dir}).Journal.Settings; p.Previous != 0 || p.PreviousAt != 0 || p.PreviousKind != 0 {
		return fmt.Errorf("dismiss left exit metadata")
	}
	journalCommand(resource)
	prefs := first.Journal.Settings
	if prefs.Capacity != 1000 {
		return fmt.Errorf("wrong capacity")
	}
	prefs.Capacity = 5000
	data, _ := json.Marshal(prefs)
	r := journalCommand(request{Op: "logSet", Dir: dir, Query: "trace", Settings: string(data)})
	p := r.Journal.Settings
	if p.level(time.Now()) != 0 || p.level(time.Now().Add(logTrace)) != 2 || p.Capacity != 5000 {
		return fmt.Errorf("trace timer")
	}
	cfg := option.Options{}
	w := startJournal(dir, &cfg)
	if w == nil || cfg.Log.Level != "trace" {
		return fmt.Errorf("log settings")
	}
	hcore.Log(hcore.LogLevel_ERROR, hcore.LogType_CORE, "dns timeout private-fixture https://example.com/credential")
	(&hcore.LogInterface{}).WriteDebugMessage("outbound tcp connection private-fixture")
	(&hcore.LogInterface{}).WriteDebugMessage("found package name: " + ownerToken("org.fixture.private"))
	if err := testSwitchJournal(w); err != nil {
		w.stop()
		return err
	}
	time.Sleep(500 * time.Millisecond)
	w.pushSwitch(switchRecord{scope: chainScope, trigger: triggerManual, from: 1, to: maxNodes})
	w.stop()
	page := journalCommand(request{Op: "logGet", Dir: dir}).Journal
	if len(page.Rows) < 4 {
		return fmt.Errorf("missing real events %d", len(page.Rows))
	}
	if len(journalCommand(request{Op: "logGet", Dir: dir, ID: page.Version}).Journal.Rows) > 0 {
		return fmt.Errorf("duplicate poll")
	}
	rows, _ := json.Marshal(page.Rows)
	for _, line := range []string{"主组 #1 → #2 · 网络变化 · 当前节点复测失败", "主组 #1 → #2 · 定时测速 · 延迟更低",
		"主组 #1 → #2 · 业务复核未通过", "主组 #1 → #2 · 手动测速 · Keep Top 重新筛选",
		"第二组 #1 → #4096 · 手选节点", "主组 #1 → 负载均衡", "规则组 2 #1 → #2 · 手动测速 · 规则组选优"} {
		if !bytes.Contains(rows, []byte(line)) {
			return fmt.Errorf("missing switch event %q", line)
		}
	}
	if bytes.Contains(rows, []byte("#1 → #1 ")) || bytes.Contains(rows, []byte("负载均衡 → 负载均衡")) {
		return fmt.Errorf("logged a scheduling reference as a switch")
	}
	if bytes.Contains(rows, []byte(ownerPrefix)) || bytes.Contains(rows, []byte("org.fixture.private")) {
		return fmt.Errorf("application identity in journal")
	}
	if len(page.History) < 1 {
		return fmt.Errorf("missing switch history")
	}
	if err := testPathHistory(logPath(dir)); err != nil {
		return err
	}
	r = journalCommand(request{Op: "logArchive", Dir: dir,
		Settings: `{"ipv6":true,"server":"private-fixture","rules":[{"packageNames":["org.fixture.private"]}]}`,
		Content:  fmt.Sprintf(`[{"at":%[1]d,"kind":2},{"at":%[1]d,"kind":102,"message":"private-fixture"}]`, time.Now().UnixMicro())})
	files, err := zip.NewReader(bytes.NewReader(r.Archive), int64(len(r.Archive)))
	if err != nil || len(files.File) < 3 {
		return fmt.Errorf("invalid report")
	}
	for _, f := range files.File {
		fd, e := f.Open()
		if e != nil {
			return e
		}
		txt, e := io.ReadAll(fd)
		fd.Close()
		if e != nil || bytes.Contains(txt, []byte("private-fixture")) || bytes.Contains(txt, []byte("example.com")) ||
			bytes.Contains(txt, []byte(ownerPrefix)) || bytes.Contains(txt, []byte("org.fixture.private")) {
			return fmt.Errorf("private data in report")
		}
		if f.Name == "events.log" && (!bytes.Contains(txt, []byte("sing-box")) || !bytes.Contains(txt, []byte("App")) ||
			!bytes.Contains(txt, []byte("VPN 扩展 · 系统内存不足")) ||
			!bytes.Contains(txt, []byte("节点切换 · 主组 #1 → #2 · 网络变化"))) {
			return fmt.Errorf("missing source")
		}
	}
	if journalCommand(request{Op: "logSet", Dir: dir, Query: "stop", Settings: string(data)}).Journal.Settings.Until != 0 {
		return fmt.Errorf("trace active")
	}
	cleared := journalCommand(request{Op: "logClear", Dir: dir}).Journal
	if len(cleared.Rows) > 0 || len(cleared.History) > 0 || cleared.Settings.Previous != 0 || cleared.Settings.PreviousAt != 0 || cleared.Settings.PreviousKind != 0 || journalCommand(resource).Journal.Prompt {
		return fmt.Errorf("log clear failed")
	}
	newest := new(logWriter).encodePath(nil, pathRecord{reason: pathStall, outcome: 2})
	binary.LittleEndian.PutUint64(newest, uint64(cleared.Settings.Since+1))
	keepPathHistory(logPath(dir), newest)
	after := journalCommand(request{Op: "logGet", Dir: dir, ID: cleared.Version}).Journal
	if after.Version == cleared.Version || len(after.History) != 1 || len(after.Rows) != 0 {
		return fmt.Errorf("new path record after log clear not observed")
	}
	fmt.Fprintln(output, "Journal: hcore and sing-box, capacity, trace expiry, crash notice, safe zip and clear passed")
	return nil
}

func testPathHistory(dir string) error {
	now := time.Now().UnixMicro()
	week := now - 7*dayMicros
	w := new(logWriter)
	var batch []byte
	for _, stamp := range []int64{week - dayMicros, week} {
		record := w.encodePath(nil, pathRecord{reason: pathStall, outcome: 2})
		binary.LittleEndian.PutUint64(record, uint64(stamp))
		batch = append(batch, record...)
	}
	for range historyLimit + 1 {
		batch = w.encodePath(batch, pathRecord{reason: pathBusiness, outcome: 4})
	}
	keepPathHistory(dir, batch)
	if h := pathHistory(dir, 0); len(h) != historyLimit+1 || h[len(h)-1].At != week {
		return fmt.Errorf("incorrect path history after rollover: %d", len(h))
	}
	request := request{Content: fmt.Sprintf(`[{"at":%d,"level":3,"kind":244,"age":8,"idle":456789012,"reason":11,"message":"private-fixture"}]`, week)}
	raw, err := archiveLogs(dir, logSettings{Capacity: 1}, request, []logEntry{{At: now}})
	if err != nil {
		return err
	}
	report, err := zip.NewReader(bytes.NewReader(raw), int64(len(raw)))
	if err != nil {
		return err
	}
	fd, err := report.Open("incidents.log")
	if err != nil {
		return err
	}
	defer fd.Close()
	txt, err := io.ReadAll(fd)
	if err != nil || !bytes.Contains(txt, []byte("持续断流")) || !bytes.Contains(txt, []byte("多站点访问失败")) ||
		!bytes.Contains(txt, []byte("原因 11 · 运行 8 秒")) || bytes.Contains(txt, []byte("456789012")) ||
		bytes.Contains(txt, []byte("private-fixture")) {
		return fmt.Errorf("incident history truncated or leaked")
	}
	return nil
}

func testSwitchJournal(w *logWriter) error {
	c := newController(settings{TestURL: "https://example.com/private-fixture", AutoMode: "lowest"}, 2)
	c.engine = &proxySet{journal: w}
	c.state.Active = 0
	c.job = &batch{trigger: triggerNetwork, activeFailure: reasonRetryFailed, previous: c.state.clone()}
	c.state.Delays = []int{-1, 25}
	c.recordSwitchLocked(0, false)
	c.recordSwitchLocked(1, false)
	c.state.Delays[0] = 100
	c.job.trigger = triggerSchedule
	c.recordSwitchLocked(1, false)
	c.job.trigger, c.job.pick = triggerTest, reasonKeep
	c.recordSwitchLocked(1, false)
	c.healthDecision = true
	c.recordSwitchLocked(1, false)
	c.healthDecision = false
	c.recordSwitchLocked(1, true)
	c.state.Distributed = true
	c.recordSwitchLocked(1, true)
	pool := &rulePool{ordinal: 1}
	c.recordRuleSwitchLocked(pool, 1)
	c.recordRuleSwitchLocked(pool, 2)
	bad := (&logWriter{}).encodeSwitch(nil, switchRecord{scope: chainScope, trigger: triggerManual, from: 1, to: 2})
	for _, offset := range []int{9, 10, 11, 13, 15} {
		corrupt := bytes.Clone(bad)
		corrupt[offset] = 255
		if switchMessage(corrupt) != "" {
			return fmt.Errorf("accepted corrupt switch record %d", offset)
		}
	}
	return nil
}

// Keep the real data-plane fixture independent of file rotation and clock timing.
func watchSwitches(c *controller) (<-chan switchRecord, func()) {
	c.mu.Lock()
	defer c.mu.Unlock()
	saved := c.engine.journal
	events := make(chan switchRecord, 32)
	c.engine.journal = &logWriter{switches: events}
	return events, func() {
		c.mu.Lock()
		c.engine.journal = saved
		c.mu.Unlock()
	}
}

func requireSwitch(events <-chan switchRecord, expected switchRecord) {
	select {
	case event := <-events:
		if event != expected {
			panic(fmt.Sprintf("got switch %+v, want %+v", event, expected))
		}
	default:
		panic(fmt.Sprintf("missing switch %+v", expected))
	}
}
