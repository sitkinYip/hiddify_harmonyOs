// Build-only adapter to v6.2.1's rule-specific automatic groups.
package config

import "github.com/sagernet/sing-box/option"

const HarmonyRuleKeep = ruleGroupKeepTopDefault

func HarmonyRuleBalance(mode, strategy, choice string, members []string) *option.BalancerOutboundOptions {
	if choice == "balance" || choice == "" && startsOnBalance(mode) {
		return balanceGroupOptions(&HiddifyOptions{DefaultProxy: mode, BalancerStrategy: strategy}, members)
	}
	return &option.BalancerOutboundOptions{
		Outbounds: members, Strategy: "lowest-delay", DelayAcceptableRatio: 2, Tolerance: BalancerTolerance,
		ToleranceRatio: BalancerToleranceRatio,
	}
}
