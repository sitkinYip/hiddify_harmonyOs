// This build overlay lives in v6.2.1's hcore package. Use the upstream
// probes without installing its process-global daemon or opening an RPC port.
package hcore

import (
	"context"
	"errors"
	"net"
	"net/http"
	"slices"

	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
)

// HarmonyServiceSites validates requests against the pinned registry. The
// caller may select IDs, never supply a URL or an arbitrary HTTP request.
func HarmonyServiceSites(ids []string) []string {
	sites := make([]string, 0, len(serviceProbes))
	for _, probe := range serviceProbes {
		if len(ids) == 0 || slices.Contains(ids, probe.id) {
			sites = append(sites, probe.id)
		}
	}
	if len(ids) != 0 && len(ids) != len(sites) {
		return nil
	}
	return sites
}

// HarmonyCheckServices runs exactly the requested subset through one pinned
// outbound. Every redirect and follow-up request uses the same outbound.
func HarmonyCheckServices(ctx context.Context, out N.Dialer, ids []string, send func(*ServiceCheckReport) error) error {
	sites := HarmonyServiceSites(ids)
	if len(sites) == 0 || out == nil {
		return errors.New("no service or outbound")
	}
	var selected []serviceProbe
	for _, probe := range serviceProbes {
		if slices.Contains(sites, probe.id) {
			selected = append(selected, probe)
		}
	}
	transport := chromeTransport{dial: func(ctx context.Context, address string) (net.Conn, error) {
		return out.DialContext(ctx, N.NetworkTCP, M.ParseSocksaddr(address))
	}}
	return runServiceChecks(ctx, "", selected, harmonyTransport{transport}, send)
}

type harmonyTransport struct{ http.RoundTripper }

func (t harmonyTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	if r.URL.Scheme != "https" || r.URL.User != nil {
		return nil, errors.New("unexpected service redirect")
	}
	return t.RoundTripper.RoundTrip(r)
}
