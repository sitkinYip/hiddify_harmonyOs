package config

import (
	"errors"
	"strings"

	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/common/json/badoption"
)

// HarmonyMixed uses the pinned app's listeners, authentication and source
// guards. The platform owns its TUN, so do not let setInbound create one.
func HarmonyMixed(h *HiddifyOptions) ([]option.Inbound, []option.Rule, error) {
	if (h.AllowConnectionFromLAN || h.LocalProxyAuth) && strings.TrimSpace(h.ProxySecret) == "" {
		return nil, nil, errors.New("proxy password required")
	}
	var in []option.Inbound
	for _, listener := range proxyListeners(h, shouldEnableIPv6()) {
		addr := badoption.Addr(listener.addr)
		in = append(in, option.Inbound{
			Type: "mixed", Tag: listener.tag,
			Options: &option.HTTPMixedInboundOptions{
				ListenOptions: option.ListenOptions{Listen: &addr, ListenPort: listener.port},
				Users:         listener.users,
			},
		})
	}
	guards, err := lanSharingGuardRules(in, h)
	return in, guards, err
}
