import { Want } from '@kit.AbilityKit';
import { connection, vpnExtension } from '@kit.NetworkKit';

export const BUNDLE = 'com.example.hdyownerprobevpn';
const V4 = '192.0.2.173';
const TARGET4 = '192.0.2.174';
const V6 = '2001:db8:1234:5678:9abc:def0:aaaa:1111';
const TARGET6 = '2001:db8:1234:5678:9abc:def0:aaaa:2222';

export interface Sample {
  label: string;
  tcp: boolean;
  local: connection.NetAddress;
  remote: connection.NetAddress;
}

export function probeWant(): Want {
  return { bundleName: BUNDLE, abilityName: 'ProbeVpn' };
}

function fixture(v6: boolean, tcp: boolean, index: number): Sample {
  const family = v6 ? 2 : 1;
  return { label: (v6 ? 'v6 ' : 'v4 ') + (tcp ? 'TCP' : 'UDP'), tcp: tcp,
    local: { address: v6 ? V6 : V4, family: family, port: 44001 + index },
    remote: { address: v6 ? TARGET6 : TARGET4, family: family, port: 45001 + index } };
}

export const SAMPLES: Sample[] = [fixture(false, true, 0), fixture(false, false, 1),
  fixture(true, true, 2), fixture(true, false, 3)];

function host(ip: string, v6: boolean): vpnExtension.LinkAddress {
  return { address: { address: ip, family: v6 ? 2 : 1 }, prefixLength: v6 ? 128 : 32 };
}

function route(ip: string, v6: boolean): vpnExtension.RouteInfo {
  return { interface: 'vpn-tun', destination: host(ip, v6),
    gateway: { address: v6 ? '' : '0.0.0.0', family: v6 ? 2 : 1 },
    hasGateway: false, isDefaultRoute: false };
}

export function fixtureConfig(): vpnExtension.VpnConfig {
  return {
    addresses: [host(V4, false), host(V6, true)],
    routes: [route(TARGET4, false), route(TARGET6, true)],
    trustedApplications: [BUNDLE], mtu: 1280, isIPv4Accepted: true, isIPv6Accepted: true,
    isBlocking: false, dnsAddresses: []
  };
}

// A connected emulator, another VPN or an unavailable network inventory
// prevents the experiment. No call here changes the system's network state.
export function isolated(): boolean {
  try {
    return connection.getAllNetsSync().length === 0 && connection.getDefaultNetSync().netId === 0;
  } catch {
    return false;
  }
}

function matches(item: connection.LinkAddress, ip: string, width: number): boolean {
  return item.address.address.toLowerCase() === ip && item.prefixLength === width;
}

export function fixtureNet(): connection.NetHandle | undefined {
  try {
    const handles = connection.getAllNetsSync();
    if (handles.length !== 1 || handles[0].netId <= 0) {
      return undefined;
    }
    const handle = handles[0];
    const current = connection.getDefaultNetSync().netId;
    if (current && current !== handle.netId) {
      return undefined;
    }
    const media = connection.getNetCapabilitiesSync(handle).bearerTypes;
    if (media.length !== 1 || media[0] !== connection.NetBearType.BEARER_VPN) {
      return undefined;
    }
    const props = connection.getConnectionPropertiesSync(handle);
    if (!props.linkAddresses.some((x: connection.LinkAddress): boolean => matches(x, V4, 32)) ||
      !props.linkAddresses.some((x: connection.LinkAddress): boolean => matches(x, V6, 128))) {
      return undefined;
    }
    if (props.routes.length !== 2 || props.routes.some((r: connection.RouteInfo): boolean =>
      r.isDefaultRoute !== false || r.hasGateway !== false || !!r.isExcludedRoute) ||
      !props.routes.some((r: connection.RouteInfo): boolean => matches(r.destination, TARGET4, 32)) ||
      !props.routes.some((r: connection.RouteInfo): boolean => matches(r.destination, TARGET6, 128))) {
      return undefined;
    }
    return handle;
  } catch {
    return undefined;
  }
}

const IPv4_PAIR: number[] = [192, 0, 2, 173, 192, 0, 2, 174];
const IPv6_PAIR: number[] = [32, 1, 13, 184, 18, 52, 86, 120, 154, 188, 222, 240, 170, 170, 17, 17,
  32, 1, 13, 184, 18, 52, 86, 120, 154, 188, 222, 240, 170, 170, 34, 34];

function u16(frame: Uint8Array, at: number): number {
  return frame[at] * 256 + frame[at + 1];
}

// Match the complete tuple before calling Network Kit. Never construct a query
// from arbitrary packet fields. Reject fragments and extension headers.
export function classify(frame: Uint8Array): Sample | undefined {
  if (frame.length < 20) {
    return undefined;
  }
  const v6 = (frame[0] >> 4) === 6;
  const offset = v6 ? 40 : 20;
  if (v6 ? u16(frame, 4) + 40 !== frame.length :
    (frame[0] !== 0x45 || u16(frame, 2) !== frame.length || (u16(frame, 6) & 0x3fff) !== 0)) {
    return undefined;
  }
  const pair = v6 ? IPv6_PAIR : IPv4_PAIR;
  if (!pair.every((octet: number, i: number): boolean => frame[(v6 ? 8 : 12) + i] === octet)) {
    return undefined;
  }
  const protocol = frame[v6 ? 6 : 9];
  if (protocol === 6) {
    const size = (frame[offset + 12] >> 4) * 4;
    if (size < 20 || frame.length !== offset + size || (frame[offset + 13] & 0x17) !== 2) {
      return undefined;
    }
  } else if (protocol !== 17 || frame.length !== offset + 9 || u16(frame, offset + 4) !== 9 ||
    frame[offset + 8] !== 0x48) {
    return undefined;
  }
  const sample = SAMPLES[(v6 ? 2 : 0) + (protocol === 6 ? 0 : 1)];
  return u16(frame, offset) === sample.local.port && u16(frame, offset + 2) === sample.remote.port ? sample : undefined;
}
