package config

import (
	"github.com/sagernet/sing-box/option"
)

func HarmonyResolverRoute(address, proxy string) (option.Rule, bool) {
	return remoteDNSRouteRule(&HiddifyOptions{RemoteDnsAddress: address}, proxy)
}

// Keep HarmonyOS' private tags and scoped bootstrap transport. Delegate preset
// expansion, ordering, response filters and retries to the pinned v6.2.1 code.
func HarmonyResolverGroup(dns *option.DNSOptions, index int, address, proxy string, remote bool) error {
	selected := dns.Servers[index]
	groupTag := selected.Tag
	selected.Tag += "-primary"
	detour, resolver := "", "bootstrap"
	if remote {
		detour = proxy
		resolver = "remote-via-google"
	}
	group, members, err := getDNSGroupOptions(groupTag, selected, address, resolver, remote,
		func(string) string { return detour })
	if err != nil {
		return err
	}
	if remote {
		for _, fallback := range remoteViaProfileServers {
			server, err := getDNSServerOptions("remote-via-"+fallback.name, fallback.address, resolver, proxy)
			if err != nil {
				return err
			}
			members = append(members, *server)
			options := group.Options.(*option.GroupDNSServerOptions)
			options.Servers = append(options.Servers, server.Tag)
		}
	}
	dns.Servers[index] = *group
	dns.Servers = append(dns.Servers, selected)
	dns.Servers = append(dns.Servers, members...)
	return nil
}
