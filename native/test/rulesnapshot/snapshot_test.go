// Compiled in the pinned sing-box route/rule package by Test-Loopback.ps1.
package rule

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
)

func TestHarmonyRuleSnapshot(t *testing.T) {
	ctx := context.Background()
	root := filepath.Join(t.TempDir(), "rules")
	if err := os.Mkdir(root, 0700); err != nil {
		t.Fatal(err)
	}
	f, err := os.CreateTemp(root, ".session-*.srs")
	if err != nil {
		t.Fatal(err)
	}
	if err := f.Close(); err != nil {
		t.Fatal(err)
	}
	const tag = "hdy-set-12"
	// Even an immutable snapshot must be loaded and validated at startup.
	opts := option.RuleSet{Type: C.RuleSetTypeLocal, Format: C.RuleSetFormatBinary,
		LocalOptions: option.LocalRuleSet{Path: f.Name()}}
	if _, err := NewLocalRuleSet(ctx, nil, tag, opts); err == nil {
		t.Fatal("empty binary rule set accepted")
	}
	snapshot := &LocalRuleSet{tag: tag, fileFormat: C.RuleSetFormatBinary, path: f.Name()}
	if u := NewRuleSetUpdater(ctx, nil, []adapter.RuleSet{snapshot}); u != nil {
		u.Close()
		t.Fatal("snapshot-only session created a file watcher")
	}
	remote := &RemoteRuleSet{}
	for _, local := range []*LocalRuleSet{
		{tag: tag, fileFormat: C.RuleSetFormatBinary, path: filepath.Join(root, "mutable.srs")},
		{tag: tag, fileFormat: C.RuleSetFormatBinary, path: filepath.Join(root, ".session-user.srs")},
		{tag: tag, fileFormat: C.RuleSetFormatBinary, path: filepath.Join(filepath.Dir(root), filepath.Base(f.Name()))},
		{tag: tag, fileFormat: C.RuleSetFormatSource, path: f.Name()},
		{tag: "hdy-set-user", fileFormat: C.RuleSetFormatBinary, path: f.Name()},
	} {
		u := NewRuleSetUpdater(ctx, nil, []adapter.RuleSet{snapshot, local, remote})
		if u == nil {
			t.Fatal("mixed updater missing")
		}
		u.Close()
		if len(u.localRuleSets) != 1 || u.localRuleSets[0] != local ||
			len(u.ruleSets) != 1 || u.ruleSets[0] != remote {
			t.Fatalf("wrong watcher selection for %s %s %s", local.tag, local.fileFormat, local.path)
		}
	}
}
