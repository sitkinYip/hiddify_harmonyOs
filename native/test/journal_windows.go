package main

import (
	"archive/zip"
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"time"

	"github.com/hiddify/hiddify-core/v2/hcore"
	"github.com/sagernet/sing-box/option"
)

func testJournal() error {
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
	time.Sleep(500 * time.Millisecond)
	w.stop()
	page := journalCommand(request{Op: "logGet", Dir: dir}).Journal
	if len(page.Rows) < 4 {
		return fmt.Errorf("missing real events %d", len(page.Rows))
	}
	if len(journalCommand(request{Op: "logGet", Dir: dir, ID: page.Version}).Journal.Rows) > 0 {
		return fmt.Errorf("duplicate poll")
	}
	rows, _ := json.Marshal(page.Rows)
	if bytes.Contains(rows, []byte(ownerPrefix)) || bytes.Contains(rows, []byte("org.fixture.private")) {
		return fmt.Errorf("application identity in journal")
	}
	r = journalCommand(request{Op: "logArchive", Dir: dir,
		Settings: `{"ipv6":true,"server":"private-fixture","rules":[{"packageNames":["org.fixture.private"]}]}`,
		Content:  fmt.Sprintf("[{\"at\":%d,\"kind\":2,\"message\":\"private-fixture\"}]", time.Now().UnixMicro())})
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
		if f.Name == "events.log" && (!bytes.Contains(txt, []byte("sing-box")) || !bytes.Contains(txt, []byte("App"))) {
			return fmt.Errorf("missing source")
		}
	}
	if journalCommand(request{Op: "logSet", Dir: dir, Query: "stop", Settings: string(data)}).Journal.Settings.Until != 0 {
		return fmt.Errorf("trace active")
	}
	if len(journalCommand(request{Op: "logClear", Dir: dir}).Journal.Rows) > 0 {
		return fmt.Errorf("log clear failed")
	}
	fmt.Fprintln(output, "Journal: hcore and sing-box, capacity, trace expiry, crash notice, safe zip and clear passed")
	return nil
}
