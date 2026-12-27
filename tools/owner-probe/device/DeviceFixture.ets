import { Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { connection, vpnExtension } from '@kit.NetworkKit';
import { classify, fixtureConfig, Sample, SAMPLES } from './OwnerFixture';

export const OBSERVER = 'com.sitkinyip.hdyownervpn';
export const CLIENTS: string[] = ['com.sitkinyip.hdyownera', 'com.sitkinyip.hdyownerb'];
export const DEADLINE = 60000;
export const TAG = 'HdyOwnerPair';

// Only these locally constructed operation names and integer API codes can
// reach logs. Never include raw BusinessError messages or network properties.
export class ProbeFailure extends Error {
  constructor(stage: string, code?: number) {
    super(stage + (Number.isSafeInteger(code) ? '-' + String(code) : ''));
  }
}

export function observerWant(): Want {
  return { bundleName: OBSERVER, abilityName: 'ProbeVpn' };
}

export function observerConfig(): vpnExtension.VpnConfig {
  const config = fixtureConfig();
  config.trustedApplications = CLIENTS.slice();
  return config;
}

export interface Trial extends Sample {
  client: number;
}

function endpoint(address: connection.NetAddress, delta: number): connection.NetAddress {
  return { address: address.address, family: address.family, port: (address.port ?? 0) + delta };
}

function trials(client: number): Trial[] {
  const delta = client * SAMPLES.length;
  return SAMPLES.map((sample: Sample): Trial => {
    return { label: (client === 0 ? 'A ' : 'B ') + sample.label, client: client, tcp: sample.tcp,
      local: endpoint(sample.local, delta), remote: endpoint(sample.remote, delta) };
  });
}

export const TRIALS: Trial[] = trials(0).concat(trials(1));

export function firstPacket(frame: Uint8Array): Trial | undefined {
  if (frame.length < 20) {
    return undefined;
  }
  const offset = frame[0] >> 4 === 6 ? 40 : 20;
  if (frame.length < offset + 4) {
    return undefined;
  }
  const source = frame[offset] * 256 + frame[offset + 1];
  const destination = frame[offset + 2] * 256 + frame[offset + 3];
  const trial = TRIALS.find((t: Trial): boolean => t.local.port === source && t.remote.port === destination);
  if (!trial) {
    return undefined;
  }
  // Reuse the offline fixture's strict address, header and payload parser.
  // Compare the original port pair first. Normalise only a scratch copy for
  // that parser. The owner query always uses the original, exact trial tuple.
  const copy = new Uint8Array(frame);
  const ports = new DataView(copy.buffer);
  ports.setUint16(offset, source - trial.client * SAMPLES.length);
  ports.setUint16(offset + 2, destination - trial.client * SAMPLES.length);
  return classify(copy)?.local.port === source - trial.client * SAMPLES.length ? trial : undefined;
}

function vpnHandles(): connection.NetHandle[] {
  const result: connection.NetHandle[] = [];
  let stage = 'list-networks';
  try {
    for (const handle of connection.getAllNetsSync()) {
      stage = 'capabilities';
      if (connection.getNetCapabilitiesSync(handle).bearerTypes.includes(connection.NetBearType.BEARER_VPN)) {
        result.push(handle);
      }
    }
  } catch (err) {
    throw new ProbeFailure(stage, (err as BusinessError)?.code);
  }
  return result;
}

export function noVpn(): boolean {
  try {
    return vpnHandles().length === 0;
  } catch {
    return false;
  }
}

function contains(links: connection.LinkAddress[], host: connection.NetAddress, width: number): boolean {
  return links.some((link: connection.LinkAddress): boolean =>
    link?.address?.address?.toLowerCase() === host.address && link.prefixLength === width);
}

// Physical networks may remain connected. Only an unambiguous VPN with both
// exact local addresses and the two non-default host routes can be selected.
export function verifiedVpn(): connection.NetHandle {
  const handles = vpnHandles();
  if (handles.length !== 1 || !Number.isInteger(handles[0].netId) || handles[0].netId <= 0) {
    throw new ProbeFailure(handles.length === 0 ? 'no-vpn' : 'vpn-count');
  }
  const vpn = handles[0];
  let props: connection.ConnectionProperties;
  try {
    props = connection.getConnectionPropertiesSync(vpn);
  } catch (err) {
    throw new ProbeFailure('vpn-properties', (err as BusinessError)?.code);
  }
  if (props?.interfaceName !== 'vpn-tun') {
    throw new ProbeFailure('vpn-interface');
  }
  // API 26 can omit dnses for a VPN created with an empty DNS list.
  if (props.dnses !== undefined && (!Array.isArray(props.dnses) || props.dnses.length !== 0)) {
    throw new ProbeFailure('vpn-dns');
  }
  if (!Array.isArray(props.linkAddresses) || !contains(props.linkAddresses, SAMPLES[0].local, 32)) {
    throw new ProbeFailure('vpn-address4');
  }
  if (!contains(props.linkAddresses, SAMPLES[2].local, 128)) {
    throw new ProbeFailure('vpn-address6');
  }
  const routes = props.routes;
  if (!Array.isArray(routes) || routes.length !== 2) {
    throw new ProbeFailure('vpn-route-count');
  }
  if (routes.some((r: connection.RouteInfo): boolean => !r || r.isDefaultRoute !== false ||
    r.hasGateway !== false || !!r.isExcludedRoute || (!!r.interface && r.interface !== props.interfaceName))) {
    throw new ProbeFailure('vpn-route-flags');
  }
  const hosts = routes.map((r: connection.RouteInfo): connection.LinkAddress => r.destination);
  if (!contains(hosts, SAMPLES[0].remote, 32)) {
    throw new ProbeFailure('vpn-route4');
  }
  if (!contains(hosts, SAMPLES[2].remote, 128)) {
    throw new ProbeFailure('vpn-route6');
  }
  return vpn;
}
