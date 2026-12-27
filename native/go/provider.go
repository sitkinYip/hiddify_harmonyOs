package main

import (
	"os"
	"path/filepath"

	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
)

func (s settings) usesProvider() bool {
	return s.ChainStatus != config.ChainStatusOff && s.ChainMode != config.ChainModeProfile
}

func (s settings) fixedProvider() bool {
	return s.usesProvider() && s.ChainStatus == config.ChainStatusExtraSecurity
}

func (s settings) providerTag() string {
	return config.ChainHopTag(s.ChainStatus, s.ChainMode)
}

func (s settings) validateProvider() int {
	provider := "warp"
	switch s.ChainMode {
	case config.ChainModeWarpAuto, config.ChainModeWarp, config.ChainModeWarpAwg, config.ChainModeWarpMasque:
	case config.ChainModePsiphon:
		provider = "psiphon"
		if r := s.PsiphonRegion; r != "" && (len(r) != 2 || r[0] < 'A' || r[0] > 'Z' || r[1] < 'A' || r[1] > 'Z') {
			return badChain
		}
	default:
		return badChain
	}
	if s.ChainConsent != provider {
		return consentRequired
	}
	return ok
}

// This directory is below the app-private work directory supplied by ArkTS.
// Nothing here is shared with profile exports, settings, or offline tests.
func (s settings) providerDirectory(dir string) string {
	if s.ChainMode == config.ChainModePsiphon {
		return filepath.Join(dir, "chain-psiphon")
	}
	return filepath.Join(dir, "chain-warp")
}

func (s settings) initProviderDirectory(dir string) bool {
	path := s.providerDirectory(dir)
	if err := os.Mkdir(path, 0700); err != nil && !os.IsExist(err) {
		return false
	}
	info, err := os.Lstat(path)
	return err == nil && info.IsDir() && os.Chmod(path, 0700) == nil
}

// Exactly one instance per session. In front of a profile, every member's
// detour is checked by prepare(). Behind it, the provider is the selector's
// sole member, and can dial only through the fixed main node. DNS, proxy rules
// and the final outbound still use this selector in both directions.
func (s settings) providerOptions(built *option.Options, normalized map[string]option.Outbound, cfg *option.Options, selection *option.SelectorOutboundOptions, dir string) (option.Outbound, int) {
	var none option.Outbound
	if code := s.validateProvider(); code != ok {
		return none, code
	}
	if !validDir(dir) {
		return none, badDirectory
	}
	tag := s.providerTag()
	var expected, detour string
	if s.fixedProvider() {
		if len(selection.Outbounds) != 1 || selection.Outbounds[0] != selection.Default {
			return none, badChain
		}
		expected, detour = selectedTag, selection.Default
		selection.Default, selection.Outbounds = tag, []string{tag}
	}
	path := s.providerDirectory(dir)
	if cfg.Experimental == nil {
		cfg.Experimental = new(option.ExperimentalOptions)
	}
	// Hiddify persists its provider device pool and selector state in this
	// provider's private directory, with DNS caching on disk disabled.
	cfg.Experimental.CacheFile = &option.CacheFileOptions{Enabled: true, Path: filepath.Join(path, "devices.db")}
	if s.ChainMode == config.ChainModePsiphon {
		out := normalized[tag]
		options, valid := out.Options.(*option.PsiphonOutboundOptions)
		if !valid || out.Type != C.TypePsiphon || options.Detour != expected || options.Config != "hiddify" ||
			options.ServerEntriesFile != "" || options.UpstreamProxyURL != "" || options.EgressRegion != s.PsiphonRegion {
			return none, badChain
		}
		out.Lazy = false
		options.Detour = detour
		options.Scanner = &option.PsiphonScannerOptions{Enabled: new(bool)}
		options.DataDirectory = path
		if detour == "" {
			options.DomainResolver = &option.DomainResolveOptions{Server: "bootstrap", Strategy: s.bootstrapStrategy()}
		}
		return out, ok
	}
	peer, present := normalized[tag]
	if !present || peer.Type != C.TypeWARP {
		return none, badChain
	}
	endpoint := option.Endpoint(peer)
	warp, valid := endpoint.Options.(*option.WARPEndpointOptions)
	if !valid || warp.Detour != expected || warp.Profile.Detour != config.OutboundDirectFragmentTag ||
		warp.Server != "" || warp.Scanner != nil || warp.Profile.License != "" {
		return none, badChain
	}
	warp.Detour = detour
	endpoint.Lazy = false
	cfg.Endpoints = []option.Endpoint{endpoint}
	// Only the registration API uses this helper. It must not be a member
	// of the selector. Bootstrap DNS cannot depend on the unregistered hop.
	helper := normalized[config.OutboundDirectFragmentTag]
	direct, valid := helper.Options.(*option.DirectOutboundOptions)
	if !valid || helper.Type != C.TypeDirect || direct.Detour != "" || !direct.TLSFragment.Enabled {
		return none, badChain
	}
	direct.DomainResolver = &option.DomainResolveOptions{Server: "bootstrap", Strategy: s.bootstrapStrategy()}
	return helper, ok
}

func (p *proxySet) providerStatus() string {
	if p == nil || p.provider == nil {
		return ""
	}
	switch stage := p.provider.Status(); stage {
	case adapter.StatusReady, adapter.StatusSearching, adapter.StatusRegistering, adapter.StatusFailed:
		return stage.String()
	default:
		return "connecting"
	}
}
