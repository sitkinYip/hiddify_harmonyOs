package rule

import (
	"path/filepath"
	"regexp"

	C "github.com/sagernet/sing-box/constant"
)

var (
	snapshotTag  = regexp.MustCompile(`^hdy-set-[0-9]+$`)
	snapshotName = regexp.MustCompile(`^\.session-[0-9]+\.srs$`)
)

// Match only the private binary session files emitted by routingPolicy.loadTags.
// On any naming change keep upstream's watcher, including its error reporting.
func (s *LocalRuleSet) harmonySnapshot() bool {
	return s.fileFormat == C.RuleSetFormatBinary && snapshotTag.MatchString(s.tag) &&
		filepath.Base(filepath.Dir(s.path)) == "rules" && snapshotName.MatchString(filepath.Base(s.path))
}
