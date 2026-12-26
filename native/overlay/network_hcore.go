package hcore

import "context"

// Reuse the exact v6.2.1 network checks and connectivity recommendation
// without bringing up an RPC server or a VPN.
func HarmonyNetworkCheck(ctx context.Context, send func(*NetworkCheckReport) error) error {
	return runNetworkChecks(ctx, defaultNetworkProbes(), send)
}
