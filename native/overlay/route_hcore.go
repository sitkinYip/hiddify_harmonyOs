// Installed as a build overlay on hcore v6.2.1, alongside the service
// checker. Use this VPN's existing box, resolvers and rule store. Do not bind
// the process-global instance or start a second listener.
package hcore

import (
	"context"

	"github.com/sagernet/sing-box/daemon"
)

func HarmonyTestRoute(ctx context.Context, service *daemon.StartedService, req *RouteTestRequest) *RouteTestResponse {
	var local HiddifyInstance
	local.startedService.Store(service)
	return local.TestRoute(ctx, req)
}
