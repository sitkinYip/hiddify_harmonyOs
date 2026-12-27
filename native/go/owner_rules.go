package main

import (
	"slices"
	"strings"
)

func displayRule(value string) string {
	if strings.Contains(value, "package_name=") {
		return "package_name"
	}
	if strings.Contains(value, "package_name_regex=") {
		return "rule"
	}
	return value
}

func (r routeRule) validOwnerRule() bool {
	if len(r.PackageNames) == 0 {
		return true
	}
	if len(r.PackageNames) > 256 || (r.Outbound != "block" && r.Outbound != "proxy") ||
		(r.Outbound == "block" && strings.TrimSpace(r.ProxyFilter) != "") ||
		slices.Contains(r.Protocols, "dns") {
		return false
	}
	seen := make(map[string]bool, len(r.PackageNames))
	for _, name := range r.PackageNames {
		if !validOwnerBundle(name) || seen[name] {
			return false
		}
		seen[name] = true
	}
	return true
}

func (s settings) ownerPackages() []string {
	var names []string
	for _, r := range s.Rules {
		if r.Enabled {
			names = append(names, r.PackageNames...)
		}
	}
	slices.Sort(names)
	return slices.Compact(names)
}

// The preset resolver guard precedes ordinary policy to prevent direct
// DNS leaks. An app-specific block or proxy is at least as restrictive.
// Apply those matches in order on resolver destinations only. Keep the
// original guard intact for all other clients, including unknown owners.
func (p *routingPolicy) protectOwnerResolvers(resolver fields) {
	var overrides []fields
	for _, rule := range p.routes {
		if rule["package_name"] == nil {
			continue
		}
		match := fields{}
		guard := fields{"type": "logical", "mode": "and", "rules": []fields{resolver, match}}
		for key, value := range rule {
			switch key {
			case "action", "outbound", "no_drop":
				guard[key] = value
			default:
				match[key] = value
			}
		}
		overrides = append(overrides, guard)
	}
	p.routes = append(overrides, p.routes...)
}

// For VPN TCP/UDP only, a failed lookup skips direct routes (including
// the default direct rule). Existing blocks and proxy rules retain their
// priority. Known nonmembers and mixed-proxy clients are unaffected.
func guardUnknownOwners(rules []fields) {
	for i, rule := range rules {
		out := rule["outbound"]
		if out != directTag && out != fragmentTag {
			continue
		}
		delete(rule, "action")
		delete(rule, "outbound")
		allowed := fields{"type": "logical", "mode": "or", "rules": []fields{
			{"inbound": "vpn", "network": []string{"tcp", "udp"}, "invert": true},
			{"package_name_regex": `^hdyapp\.`},
		}}
		rules[i] = fields{"type": "logical", "mode": "and", "rules": []fields{rule, allowed},
			"action": "route", "outbound": out}
	}
}
