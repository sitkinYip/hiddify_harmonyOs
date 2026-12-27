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
  target?: string;
  network?: string;
  process?: string;
  port?: number;
}

interface Flow {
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
function decode(raw: string, count: number, hidden: boolean): Query | undefined {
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
    const i = input.index ?? -1;
    const sites = input.sites ?? [];
    if (Number.isInteger(i) && i >= -1 && i < count && Array.isArray(sites) && sites.length <= SITE_IDS.length &&
      sites.every((site: string): boolean => SITE_IDS.includes(site))) {
      return { op: input.op, index: i, sites: sites, hidden: hidden };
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

// Confined to this VPN session. Never write endpoints, queries or UID bindings
// to device storage. A recycled port is not a cache key.
export class Diagnostics {
  private owners: Map<string, string> = new Map<string, string>();
  private revision: number = 0;

  async execute(raw: string, count: number, hidden: boolean): Promise<string> {
    const request = decode(raw, count, hidden);
    if (!request) {
      return REJECT;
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
