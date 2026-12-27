import { bundleManager } from '@kit.AbilityKit';
import { connection } from '@kit.NetworkKit';
import { process } from '@kit.ArkTS';
import core from 'libhiddify.so';
import { NodeInfo, SITE_IDS } from '../profiles/NodeDiagnostics';
import { ipv4, ipv6 } from '../settings/SettingsStore';
import { RouteProbe, routeProcess, routeTarget, validRoute } from './RouteProbe';

interface Query {
  op: string;
  index?: number;
  query?: string;
  offset?: number;
  limit?: number;
  owners?: boolean;
  matches?: Record<string, boolean>;
  id?: string;
  sites?: string[];
  hidden?: boolean;
  secondary?: boolean;
  revision?: string;
  target?: string;
  network?: string;
  process?: string;
  port?: number;
}

interface Flow {
  inbound: string;
  inboundType: string;
  id: string;
  source: string;
  destination: string;
  original?: string;
  network: string;
  process: string;
}

interface Page {
  items: Flow[];
}

interface Response {
  code: number;
  connections?: Page;
  meta?: NodeInfo;
  route?: RouteProbe;
  direct?: string;
}

const REJECT = '{"code":20}';
const OPERATIONS: string[] = ['metadata', 'locate', 'services', 'inspectStatus', 'inspectCancel', 'hopTest'];
const DIRECT_OPS: string[] = ['directStart', 'directStatus', 'directCancel'];
const ROUTE_KEYS: string[] = ['code', 'route', 'destination', 'inbound', 'addresses', 'dnsFailure', 'dnsRules',
  'servers', 'rule', 'chain', 'rejection', 'hijack'];
const FLOW_KEYS: string[] = ['code', 'connections', 'items', 'total', 'matched', 'uploadTotal', 'downloadTotal',
  'id', 'network', 'inbound', 'inboundType', 'source', 'destination', 'original', 'host', 'protocol', 'rule', 'process',
  'chain', 'startedAt', 'upload', 'download', 'uploadSpeed', 'downloadSpeed'];
const META_KEYS: string[] = ['code', 'meta', 'index', 'protocol', 'port', 'server', 'exit', 'warning', 'upgrade',
  'removeAt', 'failure', 'hop', 'hopType', 'hopDelay', 'deepSearch', 'running', 'services', 'ip', 'country', 'region', 'city', 'org',
  'asn', 'id', 'category', 'status', 'detail', 'kinds', 'risk', 'reason'];
const FLOW_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// Only accept bounded diagnostic queries. Do not pass an arbitrary core
// command, profile body, file path or caller-supplied privacy flag over IPC.
function decode(raw: string, count: number, hidden: boolean, chainCount: number, chainRevision: string): Query | undefined {
  if (!raw || raw.length > 2048) {
    return undefined;
  }
  let input: Query;
  try {
    input = JSON.parse(raw) as Query;
  } catch {
    return undefined;
  }
  if (!input) {
    return undefined;
  }
  if (input.op === 'ownerProbe') {
    // This opcode accepts no host, address, port, UID or socket tuple.
    return Object.keys(input).length === 1 ? { op: input.op } : undefined;
  }
  if (DIRECT_OPS.includes(input.op)) {
    return { op: input.op };
  }
  if (input.op === 'routeTest') {
    const target = typeof input.target === 'string' ? routeTarget(input.target) : '';
    const network = input.network ?? 'tcp';
    const port = input.port ?? 0;
    const source = input.process ?? '';
    if (target && (network === 'tcp' || network === 'udp') && Number.isInteger(port) && port >= 0 && port <= 65535 &&
      typeof source === 'string' && routeProcess(source)) {
      return { op: input.op, target: target, process: source, network: network, port: port };
    }
    return undefined;
  }
  if (input.op === 'connections') {
    const query = input.query ?? '';
    const offset = input.offset ?? 0;
    if (typeof query === 'string' && query.length <= 256 && Number.isInteger(offset) && offset >= 0 && offset <= 1000000) {
      return { op: input.op, query: query, offset: offset, limit: 60, owners: input.owners === true };
    }
  } else if (input.op === 'closeConnection') {
    if (typeof input.id === 'string' && (input.id === 'all' || FLOW_ID.test(input.id))) {
      return { op: input.op, id: input.id.toLowerCase() };
    }
  } else if (OPERATIONS.includes(input.op)) {
    const secondary = input.secondary === true;
    if (secondary && (chainCount < 1 || !chainRevision || input.revision !== chainRevision)) {
      return undefined;
    }
    const i = input.index ?? -1;
    const sites = input.sites ?? [];
    if (Number.isInteger(i) && i >= -1 && i < (secondary ? chainCount : count) && Array.isArray(sites) && sites.length <= SITE_IDS.length &&
      sites.every((site: string): boolean => SITE_IDS.includes(site))) {
      const query: Query = { op: input.op, index: i, sites: sites, hidden: hidden };
      if (secondary) {
        query.secondary = true;
      }
      return query;
    }
  }
  return undefined;
}

function endpoint(input: string): connection.NetAddress | undefined {
  if (typeof input !== 'string' || !input || input.length > 54) {
    return undefined;
  }
  const match = input.match(/^(?:\[([a-fA-F0-9:.]+)\]|([0-9.]+)):(\d{1,5})$/);
  if (!match || Number(match[3]) < 1 || Number(match[3]) > 65535 ||
    !(match[1] ? ipv6(match[1]) : ipv4(match[2]))) {
    return undefined;
  }
  return { address: match[1] || match[2], family: match[1] ? 2 : 1, port: Number(match[3]) };
}

async function owner(row: Flow): Promise<string> {
  const local = endpoint(row.source);
  const remote = endpoint(row.original || row.destination);
  if (!local || !remote || local.family !== remote.family || !['tcp', 'udp'].includes(row.network)) {
    return '';
  }
  try {
    const protocol = row.network === 'tcp' ? connection.ProtocolType.PROTO_TYPE_TCP : connection.ProtocolType.PROTO_TYPE_UDP;
    const uid = await connection.getConnectOwnerUid(protocol, local, remote);
    if (!Number.isSafeInteger(uid) || uid < 0 || uid > 2147483647) {
      return '';
    }
    if (uid === process.uid) {
      return 'Hiddify';
    }
    try {
      const name = await bundleManager.getBundleNameByUid(uid);
      return typeof name === 'string' && /^[A-Za-z0-9_.-]{1,256}$/.test(name) ? name : 'UID ' + uid;
    } catch {
      return 'UID ' + uid;
    }
  } catch {
    return '';
  }
}

interface OriginSample {
  checked: number;
  named: number;
  uidOnly: number;
  denied: number;
}

function sourceCoverage(items: Flow[]): OriginSample[] {
  const groups: OriginSample[] = [];
  for (let i = 0; i < 4; i++) {
    groups.push({ checked: 0, named: 0, uidOnly: 0, denied: 0 });
  }
  // Existing TUN flows only. This never sends traffic or delays routing.
  // Limit synchronous work to 3 samples per family and transport.
  for (const row of items) {
    if (!row || row.inbound !== 'vpn' || row.inboundType !== 'tun' ||
      (row.network !== 'tcp' && row.network !== 'udp') || !FLOW_ID.test(row.id)) {
      continue;
    }
    const local = endpoint(row.source);
    const remote = endpoint(row.original || row.destination);
    if (!local || !remote || local.family !== remote.family ||
      (local.address !== '172.19.0.1' && local.address !== 'fdfe:dcba:9876::1')) {
      continue;
    }
    const tcp = row.network === 'tcp';
    const group = groups[(local.family === 1 ? 0 : 2) + (tcp ? 0 : 1)];
    if (group.checked >= 3) {
      continue;
    }
    group.checked++;
    try {
      const protocol = tcp ? connection.ProtocolType.PROTO_TYPE_TCP : connection.ProtocolType.PROTO_TYPE_UDP;
      const uid = connection.getConnectOwnerUidSync(protocol, local, remote);
      if (Number.isSafeInteger(uid) && uid >= 0 && uid <= 2147483647) {
        group.uidOnly++;
        try {
          if (bundleManager.getBundleNameByUidSync(uid)) {
            group.named++;
            group.uidOnly--;
          }
        } catch {
          // A UID match alone is insufficient to match an application rule.
        }
      }
    } catch {
      group.denied++;
    }
  }
  return groups;
}

// Confined to this VPN session. Never write endpoints, queries or UID bindings
// to device storage. A recycled port is not a cache key.
export class Diagnostics {
  private owners: Map<string, string> = new Map<string, string>();
  private revision: number = 0;
  private lastOwnerProbe: number = 0;

  async execute(raw: string, count: number, hidden: boolean, chainCount: number = 0,
    chainRevision: string = ''): Promise<string> {
    const request = decode(raw, count, hidden, chainCount, chainRevision);
    if (!request) {
      return REJECT;
    }
    if (request.op === 'ownerProbe') {
      const now = Date.now();
      if (this.lastOwnerProbe && now >= this.lastOwnerProbe && now - this.lastOwnerProbe < 3000) {
        return '{"code":23}';
      }
      this.lastOwnerProbe = now;
      const task: Promise<string> = core.command('{"op":"connections","offset":0,"limit":60}');
      const reply = JSON.parse(await task) as Response;
      const items = reply.connections?.items;
      if (reply.code !== 0 || !items || !Array.isArray(items) || items.length > 60) {
        return REJECT;
      }
      return JSON.stringify({ code: 0, samples: sourceCoverage(items) });
    }
    if (request.op === 'connections' && !request.owners) {
      this.owners.clear();
      this.revision++;
    }
    const revision = this.revision;
    if (request.owners && request.query) {
      const filter = request.query.trim().toLowerCase();
      const matches: Record<string, boolean> = {};
      this.owners.forEach((value: string, key: string): void => {
        if (value.toLowerCase().includes(filter)) {
          matches[key] = true;
        }
      });
      request.matches = matches;
    }
    const task: Promise<string> = core.command(JSON.stringify(request));
    const reply = JSON.parse(await task) as Response;
    if (reply.code !== 0) {
      return JSON.stringify({ code: Number.isInteger(reply.code) ? reply.code : 20 });
    }
    if (request.op === 'connections') {
      if (!reply.connections) {
        return REJECT;
      }
      const items = reply.connections.items;
      if (!Array.isArray(items) || items.length > 60 ||
        !items.every((item: Flow): boolean => !!item && typeof item.id === 'string' && FLOW_ID.test(item.id))) {
        return REJECT;
      }
      if (request.owners && revision === this.revision) {
        if (this.owners.size + items.length > 4096) {
          this.owners.clear();
        }
        for (let i = 0; i < items.length && revision === this.revision; i += 8) {
          await Promise.all(items.slice(i, i + 8).map(async (item: Flow): Promise<void> => {
            item.process = this.owners.get(item.id) || await owner(item);
            if (item.process && revision === this.revision) {
              this.owners.set(item.id, item.process);
            }
          }));
        }
      }
      if (!request.owners || revision !== this.revision) {
        items.forEach((item: Flow): void => { item.process = ''; });
      }
      return JSON.stringify({ code: 0, connections: reply.connections }, FLOW_KEYS);
    }
    if (DIRECT_OPS.includes(request.op)) {
      return JSON.stringify({ code: 0, direct: reply.direct });
    }
    if (request.op === 'routeTest') {
      return reply.route && validRoute(reply.route) ?
        JSON.stringify({ code: 0, route: reply.route }, ROUTE_KEYS) : REJECT;
    }
    if (request.op === 'closeConnection' || request.op === 'inspectCancel') {
      return '{"code":0}';
    }
    if (hidden && reply.meta) {
      reply.meta.port = 0;
      reply.meta.server = { ip: '', country: '', region: '', city: '', org: '', asn: '' };
    }
    return JSON.stringify({ code: 0, meta: reply.meta }, META_KEYS);
  }
}
