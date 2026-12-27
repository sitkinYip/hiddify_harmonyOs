import { vpnExtension } from '@kit.NetworkKit';
import { AppSettings, tunnelRanges, validTunnelRange } from './SettingsStore';

export function experimentalStack(current: AppSettings, next: AppSettings): string {
  const name = next.tunImplementation ?? 'gvisor';
  return name !== (current.tunImplementation ?? 'gvisor') &&
    ['sing15', 'mixed', 'system'].includes(name) ? name : '';
}

// Only active exceptions change the network card. Keeping a disabled address
// in the editor must not cause a VPN reconnect.
export function tunnelRouteKey(settings: AppSettings): string {
  return JSON.stringify(tunnelRanges(settings).slice().sort());
}

function canonicalAddress(text: string, prefix: number): string {
  const v6 = text.includes(':');
  let words: number[] = [];
  if (v6) {
    const halves = text.split('::');
    const left = halves[0] ? halves[0].split(':') : [];
    const right = halves[1] ? halves[1].split(':') : [];
    for (const word of left) {
      words.push(parseInt(word, 16));
    }
    while (words.length + right.length < 8) {
      words.push(0);
    }
    for (const word of right) {
      words.push(parseInt(word, 16));
    }
  } else {
    words = text.split('.').map((part: string): number => Number(part));
  }
  const bits = v6 ? 16 : 8;
  const masked: string[] = [];
  for (let i = 0; i < words.length; i++) {
    const shift = Math.min(bits, Math.max((i + 1) * bits - prefix, 0));
    masked.push(((words[i] >>> shift) << shift).toString(v6 ? 16 : 10));
  }
  return masked.join(v6 ? ':' : '.');
}

export function excludedRoutes(settings: AppSettings): vpnExtension.RouteInfo[] {
  const result: vpnExtension.RouteInfo[] = [];
  const found: Set<string> = new Set<string>();
  // Keep the configuration and the rebuild key in the same order. Renaming
  // or moving an inactive row must not invalidate an existing VPN.
  for (const entry of tunnelRanges(settings).slice().sort()) {
    if (!validTunnelRange(entry)) {
      throw new Error('Invalid VPN exception');
    }
    const parts = entry.split('/');
    const family = parts[0].includes(':') ? 2 : 1;
    const prefix = parts.length > 1 ? Number(parts[1]) : (family === 1 ? 32 : 128);
    const address = canonicalAddress(parts[0], prefix);
    const key = address + '/' + prefix;
    if (found.has(key)) {
      continue;
    }
    found.add(key);
    result.push({
      interface: 'vpn-tun',
      destination: { address: { address: address, family: family }, prefixLength: prefix },
      gateway: { address: family === 1 ? '0.0.0.0' : '', family: family },
      hasGateway: false, isDefaultRoute: false, isExcludedRoute: true
    });
  }
  return result;
}
