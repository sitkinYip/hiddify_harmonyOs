package main

import (
	"bytes"
	"compress/zlib"
	"context"
	"encoding/binary"
	"io"
	"os"
	"regexp"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/sagernet/sing-box/common/srs"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/route/rule"
	singjson "github.com/sagernet/sing/common/json"
	"github.com/sagernet/sing/common/json/badoption"
)

const (
	maxRuleFile     = 12 << 20
	maxRuleDecoded  = 32 << 20
	maxRuleRows     = 4096
	maxRulePatterns = 256
)

// DNS routes cannot contain destination IP conditions. The allowed headless
// conditions are destination alternatives in sing-box, so separating them
// preserves the packet match while exposing only domain alternatives to DNS.
type ruleGroup struct {
	domains, ips option.PlainRuleSet
	compiled     [2][]byte
}

func loadRuleSource(path string) (ruleGroup, bool) {
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > maxRuleFile {
		return ruleGroup{}, false
	}
	f, err := os.Open(path)
	if err != nil {
		return ruleGroup{}, false
	}
	defer f.Close()
	if opened, err := f.Stat(); err != nil || !os.SameFile(info, opened) {
		return ruleGroup{}, false
	}
	data, err := io.ReadAll(io.LimitReader(f, maxRuleFile+1))
	if err != nil {
		return ruleGroup{}, false
	}
	return parseRuleSource(data, strings.HasSuffix(path, ".srs"))
}

// Called before an imported file replaces the last known good copy. Use
// precisely the same parser and upstream constructors as during startup.
func validateRuleSource(data []byte, binary bool) bool {
	group, valid := parseRuleSource(data, binary)
	if !valid {
		return false
	}
	for _, set := range []option.PlainRuleSet{group.domains, group.ips} {
		for _, r := range set.Rules {
			if _, err := rule.NewHeadlessRule(context.Background(), r); err != nil {
				return false
			}
		}
	}
	return true
}

func validPatterns(patterns []string) bool {
	if len(patterns) > maxRulePatterns {
		return false
	}
	for _, expr := range patterns {
		if expr == "" || len(expr) > 1024 {
			return false
		}
		if _, err := regexp.Compile(expr); err != nil {
			return false
		}
	}
	return true
}

func parseRuleSource(data []byte, binary bool) (group ruleGroup, valid bool) {
	if len(data) == 0 || len(data) > maxRuleFile {
		return ruleGroup{}, false
	}
	var rows []option.HeadlessRule
	if binary {
		if !preflightSRS(data, &group) {
			return ruleGroup{}, false
		}
		set, err := srs.Read(bytes.NewReader(data), false)
		if err != nil {
			return ruleGroup{}, false
		}
		rows = set.Options.Rules
	} else {
		rows = jsonMatchers(data)
	}
	if len(rows) == 0 || len(rows) > maxRuleRows {
		return ruleGroup{}, false
	}
	var patterns, keywords int
	for _, row := range rows {
		r := row.DefaultOptions
		patterns += len(r.DomainRegex)
		keywords += len(r.DomainKeyword)
		if patterns > maxRulePatterns || keywords > 4096 || !validPatterns(r.DomainRegex) {
			return ruleGroup{}, false
		}
		for _, values := range [][]string{r.Domain, r.DomainSuffix, r.DomainKeyword} {
			for _, v := range values {
				if len(v) > 253 || strings.Trim(v, ".") == "" || strings.ContainsAny(v, "/:@*") ||
					strings.IndexFunc(v, unicode.IsSpace) >= 0 || strings.IndexFunc(v, unicode.IsControl) >= 0 || !utf8.ValidString(v) {
					return ruleGroup{}, false
				}
			}
		}
		for _, prefix := range r.IPCIDR {
			if prefix == nil {
				return ruleGroup{}, false
			}
		}
		hasIPs := len(r.IPCIDR) > 0 || r.IPSet != nil
		hasDomains := r.DomainMatcher != nil || r.AdGuardDomainMatcher != nil ||
			len(r.Domain)+len(r.DomainSuffix)+len(r.DomainKeyword)+len(r.DomainRegex) > 0
		if !hasIPs && !hasDomains {
			return ruleGroup{}, false
		}
		if hasIPs {
			ip := option.DefaultHeadlessRule{IPCIDR: r.IPCIDR, IPSet: r.IPSet}
			group.ips.Rules = append(group.ips.Rules, option.HeadlessRule{Type: C.RuleTypeDefault, DefaultOptions: ip})
		}
		if hasDomains {
			r.IPCIDR, r.IPSet = nil, nil
			group.domains.Rules = append(group.domains.Rules, option.HeadlessRule{Type: C.RuleTypeDefault, DefaultOptions: r})
		}
	}
	return group, true
}

// Positive destination matchers only. A downloaded file cannot select an
// action, fetch further resources, inspect apps/interfaces or invert a match.
func jsonMatchers(data []byte) []option.HeadlessRule {
	// Bound allocations for pathological arrays before decoding listable fields.
	if !utf8.Valid(data) || bytes.Count(data, []byte("{")) > maxRuleRows+1 ||
		bytes.Count(data, []byte(",")) > 300000 {
		return nil
	}
	var src struct {
		Version uint8 `json:"version"`
		Rules   []struct {
			Type    string                                    `json:"type"`
			Domain  badoption.Listable[string]                `json:"domain"`
			Suffix  badoption.Listable[string]                `json:"domain_suffix"`
			Keyword badoption.Listable[string]                `json:"domain_keyword"`
			Regex   badoption.Listable[string]                `json:"domain_regex"`
			IPCIDR  badoption.Listable[*badoption.Prefixable] `json:"ip_cidr"`
		} `json:"rules"`
	}
	err := singjson.UnmarshalContextDisallowUnknownFields(context.Background(), data, &src)
	if err != nil || src.Version == 0 || src.Version > C.RuleSetVersionCurrent {
		return nil
	}
	rows := make([]option.HeadlessRule, 0, len(src.Rules))
	for _, r := range src.Rules {
		if r.Type != "" && r.Type != C.RuleTypeDefault {
			return nil
		}
		rows = append(rows, option.HeadlessRule{Type: C.RuleTypeDefault,
			DefaultOptions: option.DefaultHeadlessRule{Domain: r.Domain, DomainSuffix: r.Suffix,
				DomainKeyword: r.Keyword, DomainRegex: r.Regex, IPCIDR: r.IPCIDR}})
	}
	return rows
}

// The pinned srs.Read accepts many match types and uses declared slice sizes
// before it knows whether the compressed stream contains that much data. Scan
// the v1..5 framing first. Bound inflation and every size before allocation,
// and consume the zlib checksum and exact EOF, including the final invert byte.
func preflightSRS(data []byte, group *ruleGroup) bool {
	if len(data) < 5 || !bytes.Equal(data[:3], srs.MagicBytes[:]) || data[3] == 0 || data[3] > C.RuleSetVersionCurrent {
		return false
	}
	src := bytes.NewReader(data[4:])
	z, err := zlib.NewReader(src)
	if err != nil {
		return false
	}
	defer z.Close()
	plain, err := io.ReadAll(io.LimitReader(z, maxRuleDecoded+1))
	if err != nil || len(plain) > maxRuleDecoded || src.Len() != 0 {
		return false
	}
	r := bytes.NewBuffer(plain)
	count, err := binary.ReadUvarint(r)
	if err != nil || count == 0 || count > maxRuleRows {
		return false
	}
	var parts [2][][][]byte
	for range count {
		if kind, err := r.ReadByte(); err != nil || kind != 0 {
			return false
		}
		var seen [256]bool
		var items [2][][]byte
		for {
			start := len(plain) - r.Len()
			item, err := r.ReadByte()
			if err != nil || seen[item] {
				return false
			}
			if item == 0xff {
				if invert, err := r.ReadByte(); err != nil || invert != 0 {
					return false
				}
				break
			}
			seen[item] = true
			switch item {
			case 2, 16: // domain / AdGuard compiled trie
				if _, err := r.ReadByte(); err != nil {
					return false
				}
				for _, width := range []uint64{8, 8, 1} {
					n, err := binary.ReadUvarint(r)
					if err != nil || n == 0 || n > uint64(r.Len())/width {
						return false
					}
					r.Next(int(n * width))
				}
			case 3, 4: // domain_keyword / domain_regex
				n, err := binary.ReadUvarint(r)
				if err != nil || n == 0 || n > 4096 {
					return false
				}
				for range n {
					size, err := binary.ReadUvarint(r)
					if err != nil || size == 0 || size > 1024 || size > uint64(r.Len()) {
						return false
					}
					r.Next(int(size))
				}
			case 6: // destination address ranges
				if !scanIPRanges(r) {
					return false
				}
			default:
				return false
			}
			part := 0
			if item == 6 {
				part = 1
			}
			items[part] = append(items[part], plain[start:len(plain)-r.Len()])
		}
		for i, chunks := range items {
			if len(chunks) > 0 {
				parts[i] = append(parts[i], chunks)
			}
		}
	}
	if r.Len() != 0 {
		return false
	}
	for i, rows := range parts {
		if len(rows) == 0 {
			continue
		}
		if len(parts[1-i]) == 0 {
			group.compiled[i] = data
		} else {
			group.compiled[i] = projectSRS(data[:4], rows)
		}
	}
	return true
}

// A mixed binary collection needs separate DNS-safe and IP views. Preserve
// each encoded matcher verbatim instead of expanding tries into domain lists.
func projectSRS(header []byte, rows [][][]byte) []byte {
	var output bytes.Buffer
	output.Write(header)
	z := zlib.NewWriter(&output)
	z.Write(binary.AppendUvarint(nil, uint64(len(rows))))
	for _, row := range rows {
		z.Write([]byte{0})
		for _, chunk := range row {
			z.Write(chunk)
		}
		z.Write([]byte{0xff, 0})
	}
	z.Close()
	return output.Bytes()
}

func scanIPRanges(r *bytes.Buffer) bool {
	v, err := r.ReadByte()
	if err != nil || v != 1 || r.Len() < 8 {
		return false
	}
	n := binary.BigEndian.Uint64(r.Next(8))
	if n == 0 || n > 300000 {
		return false
	}
	for range n {
		size, err := binary.ReadUvarint(r)
		if err != nil || size != 4 && size != 16 {
			return false
		}
		from := r.Next(int(size))
		end, err := binary.ReadUvarint(r)
		if err != nil || end != size || end > uint64(r.Len()) || bytes.Compare(from, r.Next(int(end))) > 0 {
			return false
		}
	}
	return true
}
