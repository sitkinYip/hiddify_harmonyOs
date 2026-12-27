package main

import (
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/hiddify/warpscan"
	"github.com/sagernet/sing-box/option"
	"golang.org/x/net/idna"
)

// Only a projection of the selected direction ever crosses the bridge. Use
// upstream's own option names, but never accept an arbitrary outbound document.
type providerConfiguration struct {
	Warp       *config.ChainWarpOptions
	Psiphon    *config.ChainPsiphonOptions
	KeepServer bool
}

func (s settings) providerHop() config.ChainHopOptions {
	hop := config.ChainHopOptions{Mode: s.ChainMode}
	if s.ChainMode == config.ChainModePsiphon {
		if s.Provider.Psiphon != nil {
			hop.Psiphon = *s.Provider.Psiphon
		} else {
			// Existing grants predate service discovery. Keep those connections
			// unchanged until the user saves the updated service form.
			hop.Psiphon.Scanner = &config.ChainPsiphonScannerOptions{Enabled: new(bool)}
		}
		hop.Psiphon.Region = s.PsiphonRegion
	} else if s.Provider.Warp != nil {
		hop.Warp = *s.Provider.Warp
	} else {
		hop.Warp.Endpoint = config.WarpEndpointProfile
	}
	return hop
}

func (s settings) validProviderFields() bool {
	if s.ChainMode == config.ChainModePsiphon {
		p := s.Provider.Psiphon
		if s.Provider.Warp != nil {
			return false
		}
		if p == nil {
			return true
		}
		if p.Region != "" || p.Scanner != nil || !slices.Contains([]string{"", "auto", "direct", "cdn", "inproxy"}, p.ProtocolMode) ||
			(s.fixedProvider() && (p.ProtocolMode == "inproxy" || p.BeastMode)) ||
			(p.ProtocolMode != "inproxy" && p.ConduitPairingID != "") || len(p.ConduitPairingID) > 512 {
			return false
		}
		if p.OSLRootURL != "" {
			u, err := url.Parse(p.OSLRootURL)
			if err != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil || u.Fragment != "" || len(p.OSLRootURL) > 2048 {
				return false
			}
		}
		return true
	}
	if s.Provider.Psiphon != nil {
		return false
	}
	w := s.Provider.Warp
	if w == nil {
		return true
	}
	masque := s.ChainMode == config.ChainModeWarpAuto || s.ChainMode == config.ChainModeWarpMasque
	awg := s.ChainMode == config.ChainModeWarpAuto || s.ChainMode == config.ChainModeWarpAwg
	if len(w.LicenseKey) > 512 || w.MTU > 1500 || (w.MTU > 0 && (w.MTU < 576 || (masque && w.MTU < 1280))) {
		return false
	}
	if s.fixedProvider() && (w.Endpoint != config.WarpEndpointProfile || w.Awg != nil || w.Masque != nil ||
		w.NoiseMode != "" || w.Noise != "" || w.NoiseSize != "" || w.NoiseDelay != "") {
		return false
	}
	if w.Endpoint != config.WarpEndpointCustom && (w.CleanIP != "" || w.CleanPort != 0) {
		return false
	}
	if w.Endpoint != config.WarpEndpointScan && w.Scanner != nil {
		return false
	}
	switch w.Endpoint {
	case config.WarpEndpointProfile:
	case config.WarpEndpointCustom:
		if s.ChainMode == config.ChainModeWarpMasque || !providerHost(w.CleanIP) {
			return false
		}
	case config.WarpEndpointScan:
		if !validWarpDiscovery(w.Scanner) {
			return false
		}
	default:
		return false
	}
	if m := w.Masque; m != nil {
		if !masque || !slices.Contains([]string{"", "auto", "h2", "h3"}, m.VHTTP) ||
			(m.ServerName != "" && !providerHost(m.ServerName)) || (m.ECHQueryServerName != "" && !providerHost(m.ECHQueryServerName)) ||
			len(m.ECHConfig) > 4096 || m.TLSFragmentFallbackDelay < 0 || m.TLSFragmentFallbackDelay > 60000 ||
			(m.UDPInitialPacketSize != 0 && (m.UDPInitialPacketSize < 1200 || m.UDPInitialPacketSize > 1500)) ||
			min(m.UDPTimeout, m.UDPKeepalivePeriod, m.ReconnectDelay) < 0 ||
			max(m.UDPTimeout, m.UDPKeepalivePeriod, m.ReconnectDelay) > 86400 {
			return false
		}
	}
	if a := w.Awg; a != nil {
		if !awg || a.Jc > 128 || a.Jmin > a.Jmax || min(a.Jc, a.Jmin, a.Jmax, a.S1, a.S2, a.S3, a.S4) < 0 ||
			max(a.Jmax, a.S1, a.S2, a.S3, a.S4) > 1500 {
			return false
		}
		for _, field := range []string{a.H1, a.H2, a.H3, a.H4, a.I1, a.I2, a.I3, a.I4, a.I5} {
			if len(field) > 4096 {
				return false
			}
		}
	}
	return (w.Noise == "" || validRange(w.Noise, 0, 128)) &&
		(w.NoiseSize == "" || validRange(w.NoiseSize, 0, 1500)) && (w.NoiseDelay == "" || validRange(w.NoiseDelay, 0, 10000)) &&
		slices.Contains([]string{"", "m4", "random", "quic", "quic-mimic", "dns", "dns-cloudflare", "sip", "stun"}, w.NoiseMode)
}

func providerHost(host string) bool {
	host = strings.ToLower(host)
	if host == "" || len(host) > 253 || slices.Contains([]string{"auto", "default", "random"}, host) {
		return false
	}
	if addr, err := netip.ParseAddr(host); err == nil {
		return addr.Zone() == ""
	}
	if _, err := idna.Lookup.ToASCII(host); err != nil {
		return false
	}
	return !strings.Contains(host, "..") && !strings.HasPrefix(host, ".")
}

// The service can only try its own published endpoints. These lists are
// imported from the pinned core, never from the subscription or a remote URL.
func validWarpDiscovery(scan *config.ChainWarpScannerOptions) bool {
	if scan == nil {
		return true
	}
	if scan.Count < 0 || scan.Count > 256 || scan.Concurrency < 0 || scan.Concurrency > 16 ||
		scan.Timeout < 0 || scan.Timeout > 60000 || scan.MaxRTT < 0 || scan.MaxRTT > 60000 ||
		len(scan.Ports) > 64 || len(scan.CIDRs) > 64 || len(scan.NoisePresets) != 0 ||
		scan.ChainSearchOptions != (config.ChainSearchOptions{}) {
		return false
	}
	for _, port := range scan.Ports {
		if !slices.Contains(warpscan.WireGuardPorts, port) && !slices.Contains(warpscan.MASQUEPorts, port) {
			return false
		}
	}
	for _, value := range scan.CIDRs {
		prefix, err := netip.ParsePrefix(value)
		if err != nil || (!slices.Contains(warpscan.WireGuardCIDRs, prefix) &&
			!slices.Contains(warpscan.MASQUEHTTP2CIDRs, prefix) && !slices.Contains(warpscan.MASQUEQUICCIDRs, prefix)) {
			return false
		}
	}
	return true
}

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
	if !s.validProviderFields() {
		return badChain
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
		if s.fixedProvider() || s.Provider.Psiphon == nil {
			options.Scanner = &option.PsiphonScannerOptions{Enabled: new(bool)}
		}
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
	want := s.providerHop().Warp
	if !valid || warp.Detour != expected || warp.Profile.Detour != config.OutboundDirectFragmentTag ||
		warp.Server != want.CleanIP || warp.ServerPort != want.CleanPort ||
		(warp.Scanner != nil) != (want.Endpoint == config.WarpEndpointScan) || warp.Profile.License != want.LicenseKey {
		return none, badChain
	}
	warp.Detour = detour
	if detour == "" && warp.Server != "" {
		warp.DomainResolver = &option.DomainResolveOptions{Server: "bootstrap", Strategy: s.bootstrapStrategy()}
	}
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

func (p *proxySet) canRetryProvider() bool {
	return p != nil && p.provider != nil && adapter.DeepSearchAvailable(p.provider)
}

// A retry is possible only for this session's service and only while the
// service reports an exhausted initial search. No target or query is accepted.
func (p *proxySet) retryProvider() int {
	if !p.canRetryProvider() {
		return unsupportedMode
	}
	searcher, okSearch := p.provider.(adapter.DeepSearcher)
	if !okSearch || searcher.StartDeepSearch() != nil {
		return unreachable
	}
	return ok
}
