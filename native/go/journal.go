package main

import (
	"archive/zip"
	"bytes"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/hiddify/hiddify-core/v2/hcore"
	boxlog "github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
)

// Never persist an upstream message, even in trace mode. A log line can
// contain a full proxy URL or keys nested inside another JSON string.
// Discard all free-form text before crossing the process or disk boundary.
var logAreas = []string{"核心", "服务启动", "服务停止", "DNS", "路由", "入站连接", "出站连接", "连接", "规则集", "测速", "TLS", "UDP", "TCP", "网络接口", "节点选择", "流量统计", "认证", "配置", "隧道"}
var areaHints = []string{"", "started", "stopped", "dns", "router", "inbound", "outbound", "connection", "rule-set", "urltest", "tls", "udp", "tcp", "interface", "selector", "traffic", "auth", "config", "tun/"}
var reasonHints = []string{"", "deadline exceeded", "timeout", "refused", "unreachable", "no route", "certificate", "handshake", "reset by peer", "closed", "cancel", "not found", "failed", "rejected", "invalid", "exchange", "match", "dial", "lookup", "connected", "listening", "start", "shutdown", "read", "write", "cache", "query", "eof", "permission denied", "unsupported", "no such host", "network is down", "expired", "detour", "accepted", "response", "sniff", "resolve", "packet", "ping", "reload", "selected"}
var reasons = []string{"事件", "超过截止时间", "超时", "连接被拒绝", "无法到达", "无可用路由", "证书校验", "握手", "对端重置", "已关闭", "已取消", "未找到", "失败", "已拒绝", "参数无效", "交换应答", "匹配规则", "发起连接", "查询", "已连接", "开始监听", "启动", "关闭", "读取", "写入", "缓存", "查询", "对端关闭", "权限不足", "暂不支持", "域名不存在", "网络已断开", "已过期", "经由其他出站", "已接收", "收到响应", "协议识别", "解析", "数据包", "延迟检测", "重新加载", "已选择"}
var sourceNames = []string{"Core", "Service", "Config", "sing-box"}
var logLevels = []string{"trace", "debug", "info", "warn", "error", "fatal"}

const recordBytes = 16
const logLimit = 5000
const logTrace = 10 * time.Minute

type logSettings struct {
	Capacity     int   `json:"capacity"`
	Level        int   `json:"level"`
	Source       int   `json:"source"`
	Collect      int   `json:"collect"`
	Until        int64 `json:"until"`
	Since        int64 `json:"since"`
	Previous     int   `json:"previous"`
	PreviousAt   int64 `json:"previousAt,omitempty"`
	PreviousKind int   `json:"previousKind,omitempty"`
	Notified     bool  `json:"notified"`
}

type logEntry struct {
	At      int64  `json:"at"`
	Level   int    `json:"level"`
	Source  int    `json:"source"`
	Message string `json:"message"`
}
type logPage struct {
	Settings logSettings `json:"settings"`
	Rows     []logEntry  `json:"rows,omitempty"`
	Version  string      `json:"version"`
	Prompt   bool        `json:"prompt"`
}

// A stale VPN marker (11) has neither a timestamp nor an OS exit reason.
// Never carry main-process metadata across to a different incident.
func (p *logSettings) noteExit(code int, settings string, now time.Time) {
	var detail logSettings
	var at int64
	var kind int
	if code != 11 && len(settings) <= 128 && json.Unmarshal([]byte(settings), &detail) == nil && detail.Previous == code {
		if detail.PreviousAt >= 946684800000 && detail.PreviousAt <= now.UnixMilli() {
			at = detail.PreviousAt
			if at*1000 <= p.Since || at == p.PreviousAt && code == p.Previous {
				return
			}
		}
		if (code == 6 || code == 7) && detail.PreviousKind > 0 && detail.PreviousKind <= 8 {
			kind = detail.PreviousKind
		}
	}
	p.Previous, p.PreviousAt, p.PreviousKind = code, at, kind
	p.Notified = false
}

func (p logSettings) valid() bool {
	return (p.Capacity == 1000 || p.Capacity == 2500 || p.Capacity == 5000) && p.Level >= 0 && p.Level <= 5 && p.Collect >= 1 && p.Collect <= 5 && p.Source >= 0 && p.Source <= 4
}
func (p logSettings) level(now time.Time) int {
	if p.Until > now.UnixMilli() && p.Until <= now.Add(logTrace).UnixMilli() {
		return 0
	}
	return p.Collect
}
func logPath(dir string) string { return filepath.Join(dir, "hdy-diagnostics") }
func loadJournal(dir string) logSettings {
	var p logSettings
	data, err := os.ReadFile(filepath.Join(dir, "preferences"))
	if err != nil || len(data) > 2048 || json.Unmarshal(data, &p) != nil || !p.valid() {
		return logSettings{Capacity: 1000, Collect: 2}
	}
	return p
}
func saveJournal(dir string, p logSettings) error {
	data, _ := json.Marshal(p)
	path := filepath.Join(dir, "preferences")
	if err := os.WriteFile(path+".tmp", data, 0600); err != nil {
		return err
	}
	return os.Rename(path+".tmp", path)
}
func wordIndex(s string, list []string) int {
	for n := 1; n < len(list); n++ {
		if strings.Contains(s, list[n]) {
			return n
		}
	}
	return 0
}

type logWriter struct {
	dir          string
	src          <-chan *hcore.LogMessage
	release      func()
	stopCh, done chan struct{}
	factory      chan boxlog.Factory
	switches     chan switchRecord
	paths        chan pathRecord
	once         sync.Once
	last         int64
}

func configureJournal(dir string, cfg *option.Options) int {
	level := loadJournal(dir).level(time.Now())
	cfg.Log = &option.LogOptions{Level: logLevels[level], DisableColor: true}
	return level
}

func startJournal(root string, cfg *option.Options) *logWriter {
	dir := logPath(root)
	// An unavailable journal never prevents connecting. A test worker or
	// offline parser has no UI-created private directory and stays silent.
	if info, err := os.Stat(dir); err != nil || !info.IsDir() {
		return nil
	}
	level := configureJournal(dir, cfg)
	hcore.HarmonyLogLevel(hcore.LogLevel(level))
	c, release := hcore.HarmonySubscribeLogs()
	w := &logWriter{dir: dir, src: c, release: release, stopCh: make(chan struct{}), done: make(chan struct{}),
		factory: make(chan boxlog.Factory, 1), switches: make(chan switchRecord, 256), paths: make(chan pathRecord, 32)}
	go w.run()
	return w
}
func (w *logWriter) attach(f boxlog.Factory) {
	select {
	case w.factory <- f:
	default:
	}
}
func (w *logWriter) stop() {
	w.once.Do(func() { close(w.stopCh); <-w.done })
}
func segment(dir string, n int) string { return filepath.Join(dir, fmt.Sprintf("run-%d.bin", n)) }
func rotateJournal(dir string) {
	for i := 3; i > 0; i-- {
		_ = os.Rename(segment(dir, i-1), segment(dir, i))
	}
}
func (w *logWriter) encode(buf []byte, level, source, area, reason int) []byte {
	var record [recordBytes]byte
	w.last = max(w.last+1, time.Now().UnixMicro())
	binary.LittleEndian.PutUint64(record[:], uint64(w.last))
	record[8], record[9], record[10], record[11] = byte(level), byte(source), byte(area), byte(reason)
	return append(buf, record[:]...)
}
func (w *logWriter) run() {
	defer close(w.done)
	defer w.release()
	defer func() { _ = recover() }()
	rotateJournal(w.dir)
	marker := filepath.Join(w.dir, "active")
	_ = os.WriteFile(marker, []byte(strconv.Itoa(os.Getpid())), 0600)
	defer os.Remove(marker)
	var sink *os.File
	var size int
	var prev int64
	var buf []byte
	var factory boxlog.Factory
	var prefs = loadJournal(w.dir)
	activeLevel := -1
	update := func() {
		level := prefs.level(time.Now())
		if level != activeLevel {
			hcore.HarmonyLogLevel(hcore.LogLevel(level))
			if factory != nil {
				l, _ := boxlog.ParseLevel(logLevels[level])
				factory.SetLevel(l)
			}
			activeLevel = level
		}
	}
	update()
	flush := func() {
		if len(buf) == 0 {
			return
		}
		if sink != nil && size+len(buf) > 2*logLimit*recordBytes {
			sink.Close()
			sink = nil
			rotateJournal(w.dir)
		}
		if sink == nil {
			var err error
			sink, err = os.OpenFile(segment(w.dir, 0), os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0600)
			if err != nil {
				buf = buf[:0]
				return
			}
			size = 0
		}
		n, _ := sink.Write(buf)
		size += n
		buf = buf[:0]
	}
	defer func() {
		if sink != nil {
			sink.Close()
		}
	}()
	buf = w.encode(buf, 2, 0, 1, 21)
	flush()
	appendSwitch := func(change switchRecord) {
		if activeLevel <= 2 {
			buf = w.encodeSwitch(buf, change)
		}
	}
	appendPath := func(event pathRecord) {
		if activeLevel <= 2 {
			buf = w.encodePath(buf, event)
		}
	}
	tick := time.NewTicker(400 * time.Millisecond)
	defer tick.Stop()
	for {
		select {
		case <-w.stopCh:
			// Controllers have stopped. Keep the final selection even when
			// the user disconnects before the journal's next flush.
			for len(w.switches) > 0 {
				appendSwitch(<-w.switches)
			}
			for len(w.paths) > 0 {
				appendPath(<-w.paths)
			}
			buf = w.encode(buf, 2, 0, 2, 22)
			flush()
			return
		case change := <-w.switches:
			appendSwitch(change)
			if change.scope < firstRuleScope || len(buf) >= recordBytes*256 {
				flush()
			}
		case event := <-w.paths:
			appendPath(event)
			flush()
		case factory = <-w.factory:
			activeLevel = -1
			update()
		case now := <-tick.C:
			flush()
			if now.Unix() != prev {
				prev = now.Unix()
				next := loadJournal(w.dir)
				if next.Since > prefs.Since && sink != nil {
					sink.Close()
					sink = nil
				}
				prefs = next
			}
			update()
		case line, ok := <-w.src:
			if !ok {
				return
			}
			if line == nil || int(line.Level) < activeLevel {
				continue
			}
			raw := strings.ToLower(line.Message[:min(2048, len(line.Message))])
			buf = w.encode(buf, int(line.Level), int(line.Type), wordIndex(raw, areaHints), wordIndex(raw, reasonHints))
			if len(buf) >= recordBytes*256 || line.Level >= hcore.LogLevel_ERROR {
				flush()
			}
		}
	}
}

func readSegment(dir string, n int, since int64, limit int) []logEntry {
	f, err := os.Open(segment(dir, n))
	if err != nil {
		return nil
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return nil
	}
	size := info.Size() / recordBytes * recordBytes
	start := max(int64(0), size-int64(limit*recordBytes))
	data := make([]byte, size-start)
	count, _ := f.ReadAt(data, start)
	data = data[:count/recordBytes*recordBytes]
	rows := make([]logEntry, 0, len(data)/recordBytes)
	for i := len(data) - recordBytes; i >= 0; i -= recordBytes {
		b := data[i : i+recordBytes]
		t := int64(binary.LittleEndian.Uint64(b))
		if t <= since || t > time.Now().Add(time.Hour).UnixMicro() {
			continue
		}
		if b[8] == switchMarker {
			if message := switchMessage(b); message != "" {
				rows = append(rows, logEntry{At: t, Level: 2, Source: 0, Message: message})
			}
			continue
		}
		if b[8] == pathMarker {
			if message := pathMessage(b); message != "" {
				rows = append(rows, logEntry{At: t, Level: 2, Source: 0, Message: message})
			}
			continue
		}
		level, src, a, r := int(b[8]), int(b[9]), int(b[10]), int(b[11])
		if level >= len(logLevels) || src >= len(sourceNames) || a >= len(logAreas) || r >= len(reasons) {
			continue
		}
		rows = append(rows, logEntry{At: t, Level: level, Source: src, Message: logAreas[a] + " · " + reasons[r]})
	}
	return rows
}

// A fixed codebook is the only app-supplied content written into a report.
// The on-screen log can still show the precise counts from the UI.
var appKinds = []string{"应用事件", "连接正常", "网络变化", "启动连接", "正在应用设置", "流量阻断", "正在关闭", "连接失败", "VPN 已断开", "核心自检", "更新节点选择", "测速", "订阅更新", "重新检查", "设置已保存", "操作失败", "上次异常", "收到诊断请求", "配置导入"}

// Codes 100+ match VpnFault in VpnIncidents. Only export a known label,
// never the system event payload (which can include stacks and paths).
var vpnFaultKinds = [...]string{
	"终止原因未知", "终止信号", "系统内存不足类（旧记录）", "内存超限（旧记录）", "文件描述符超限", "线程超限", "CPU 超限",
	"省电清理", "温度过高", "原生崩溃", "脚本异常", "卡死", "生命周期超时", "后台任务管控", "依赖服务退出",
	"内存告警", "文件描述符告警", "线程数告警", "资源告警",
	"整机内存不足，按优先级回收", "交换空间接近耗尽", "内核 OOM 终止", "PSS 超限",
	"PSS 超过后台检测阈值的两倍", "RSS 超限", "虚拟内存区域异常（VMA）", "休眠时 JS 堆超限",
}

type appLine struct {
	At    int64 `json:"at"`
	Level int   `json:"level"`
	Kind  int   `json:"kind"`
}

// Never pass actual settings through to the report. Only booleans are
// accepted. In particular there are no app IDs, domains, paths or endpoints.
type logConfig struct {
	Connected bool `json:"connected"`
	IPv6      bool `json:"ipv6"`
	Guard     bool `json:"guard"`
	FakeDNS   bool `json:"fakeDNS"`
	SplitDNS  bool `json:"splitDNS"`
	PerApp    bool `json:"perApp"`
	HasRules  bool `json:"hasRules"`
	Chained   bool `json:"chained"`
}

func archiveLogs(dir string, p logSettings, q request, rows []logEntry) ([]byte, error) {
	var app []appLine
	if len(q.Content) > 1<<20 || (q.Content != "" && json.Unmarshal([]byte(q.Content), &app) != nil) || len(app) > logLimit {
		return nil, fmt.Errorf("invalid app logs")
	}
	for _, a := range app {
		if a.At <= p.Since || a.At > time.Now().Add(time.Minute).UnixMicro() || a.Level < 0 || a.Level >= len(logLevels) {
			continue
		}
		var message string
		switch {
		case a.Kind >= 100 && a.Kind < 100+len(vpnFaultKinds):
			message = "VPN 扩展 · " + vpnFaultKinds[a.Kind-100]
		case a.Kind >= 0 && a.Kind < len(appKinds):
			message = appKinds[a.Kind]
		default:
			continue
		}
		rows = append(rows, logEntry{a.At, a.Level, len(sourceNames), message})
	}
	slices.SortStableFunc(rows, func(a, b logEntry) int { return int(b.At - a.At) })
	var result bytes.Buffer
	writer := zip.NewWriter(&result)
	add := func(name string, v any) error {
		f, e := writer.Create(name)
		if e != nil {
			return e
		}
		return json.NewEncoder(f).Encode(v)
	}
	if err := add("metadata.json", map[string]any{"platform": "HarmonyOS", "core": "6.2.1", "arch": runtime.GOARCH, "created": time.Now().UTC(), "previousExit": p.Previous, "capture": logLevels[p.Collect], "trace": p.level(time.Now()) == 0, "capacity": p.Capacity}); err != nil {
		return nil, err
	}
	var config logConfig
	if q.Settings != "" {
		if len(q.Settings) > 1024 || json.Unmarshal([]byte(q.Settings), &config) != nil {
			return nil, fmt.Errorf("invalid report fields")
		}
		if err := add("config.json", config); err != nil {
			return nil, err
		}
	}
	writeLines := func(name string, lines []logEntry) error {
		f, e := writer.Create(name)
		if e != nil {
			return e
		}
		for i := len(lines) - 1; i >= 0; i-- {
			row := lines[i]
			src := "App"
			if row.Source < len(sourceNames) {
				src = sourceNames[row.Source]
			}
			if _, err := fmt.Fprintf(f, "%s [%s] [%s] %s\n", time.UnixMicro(row.At).UTC().Format(time.RFC3339Nano), src, logLevels[row.Level], row.Message); err != nil {
				return err
			}
		}
		return nil
	}
	if err := writeLines("events.log", rows[:min(p.Capacity, len(rows))]); err != nil {
		return nil, err
	}
	for i := 1; i <= 3; i++ {
		prev := readSegment(dir, i, p.Since, p.Capacity)
		if len(prev) > 0 {
			if err := writeLines(fmt.Sprintf("history/run-%d.log", i), prev); err != nil {
				return nil, err
			}
		}
	}
	if err := writer.Close(); err != nil {
		return nil, err
	}
	return result.Bytes(), nil
}

var journalLock sync.Mutex

func journalCommand(q request) status {
	journalLock.Lock()
	defer journalLock.Unlock()
	reply := emptyStatus(0)
	if !validDir(q.Dir) {
		return reply.withCode(badDirectory)
	}
	dir := logPath(q.Dir)
	if os.MkdirAll(dir, 0700) != nil {
		return reply.withCode(badDirectory)
	}
	prefs := loadJournal(dir)
	page := &logPage{}
	now := time.Now()
	switch q.Op {
	case "logOpen":
		abnormal := 0
		switch q.Index {
		case 1, 3, 4, 5, 6, 7, 10:
			abnormal = q.Index
		}
		if runtime.GOOS != "windows" {
			if data, err := os.ReadFile(filepath.Join(dir, "active")); err == nil {
				pid, err := strconv.Atoi(string(data))
				if err == nil && pid > 0 {
					if _, err = os.Stat("/proc/" + strconv.Itoa(pid)); os.IsNotExist(err) {
						if abnormal == 0 {
							abnormal = 11
						}
						os.Remove(filepath.Join(dir, "active"))
					}
				}
			}
		}
		if abnormal != 0 {
			prefs.noteExit(abnormal, q.Settings, now)
		}
		page.Prompt = prefs.Previous != 0 && !prefs.Notified
		prefs.Notified = true
	case "logDismiss", "logClear":
		prefs.Previous, prefs.PreviousAt, prefs.PreviousKind = 0, 0, 0
		if q.Op == "logDismiss" {
			break
		}
		prefs.Since = now.UnixMicro()
		for i := 0; i <= 3; i++ {
			_ = os.Remove(segment(dir, i))
		}
	case "logSet":
		var next logSettings
		if len(q.Settings) > 1024 || json.Unmarshal([]byte(q.Settings), &next) != nil || !next.valid() {
			return reply.withCode(badRequest)
		}
		prefs.Capacity, prefs.Level, prefs.Source, prefs.Collect = next.Capacity, next.Level, next.Source, next.Collect
		switch q.Query {
		case "trace":
			duration := logTrace
			switch q.Limit {
			case 0, 10:
			case 1, 5:
				duration = time.Duration(q.Limit) * time.Minute
			default:
				return reply.withCode(badRequest)
			}
			prefs.Until = now.Add(duration).UnixMilli()
		case "stop":
			prefs.Until = 0
		case "":
		default:
			return reply.withCode(badRequest)
		}
	}
	if prefs.Until <= now.UnixMilli() {
		prefs.Until = 0
	}
	if q.Op != "logGet" && q.Op != "logArchive" {
		if saveJournal(dir, prefs) != nil {
			return reply.withCode(badDirectory)
		}
	}
	page.Settings = prefs
	reply.Journal = page
	if q.Op == "logOpen" {
		return reply
	}
	var version strings.Builder
	fmt.Fprintf(&version, "%d.%d", prefs.Since, prefs.Capacity)
	for i := 0; i <= 3; i++ {
		if f, err := os.Stat(segment(dir, i)); err == nil {
			fmt.Fprintf(&version, ".%d.%d", f.ModTime().UnixNano(), f.Size())
		}
	}
	page.Version = version.String()
	if q.Op == "logGet" && page.Version == q.ID {
		return reply
	}
	rows := readSegment(dir, 0, prefs.Since, prefs.Capacity)
	if q.Op == "logArchive" {
		data, err := archiveLogs(dir, prefs, q, rows)
		if err != nil || len(data) > 8<<20 {
			return reply.withCode(badRequest)
		}
		reply.Archive = data
		return reply
	}
	for i := 1; i <= 3 && len(rows) < prefs.Capacity; i++ {
		rows = append(rows, readSegment(dir, i, prefs.Since, prefs.Capacity-len(rows))...)
	}
	page.Rows = rows
	return reply
}
