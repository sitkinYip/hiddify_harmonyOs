import { canonicalProtocol, ProtocolLink, decodeNodeData, encodeNodeData } from './ProtocolLink';
import { PROTOCOLS, STRUCTURED } from './ProtocolSchema';

// A document is edited in memory, then validated by the native parser on save.
// Keep unrecognized protocol-specific settings together with each entry.
interface JsonNode {
  type?: string;
  name?: string;
  tag?: string;
  server?: string;
  port?: number;
  server_port?: number;
  outbounds?: string[];
  default?: string;
  proxies?: string[];
  detour?: string;
  domain_resolver?: Object;
  method?: string;
  cipher?: string;
  security?: string;
  encryption?: string;
  tls?: Object;
}

const ENDPOINT_TYPES: string[] = ['wireguard', 'openvpn-client', 'sstp-client', 'awg'];
const GROUP_TYPES: string[] = ['selector', 'urltest', 'balancer', 'fallback', 'bridge', 'dns', 'block', 'direct'];

// Compare every setting except the top-level display label. Nested labels,
// arrays and all unknown transport options are significant.
function signature(value: Object, omit: string = ''): string {
  if (!value || typeof value !== 'object') {
    return JSON.stringify(value);
  }
  if (Array.isArray(value)) {
    return '[' + (value as Object[]).map((v: Object): string => signature(v)).join(',') + ']';
  }
  const record = value as Record<string, Object>;
  return '{' + Object.keys(record).sort().filter((k: string): boolean => k !== omit)
    .map((k: string): string => JSON.stringify(k) + ':' + signature(record[k])).join(',') + '}';
}

function child(node: Object | undefined, name: string): Object | undefined {
  return node && typeof node === 'object' ? (node as Record<string, Object>)[name] : undefined;
}

function insecure(node: JsonNode): boolean {
  const type = canonicalProtocol(node.type ?? '');
  if (type === 'socks') {
    return true;
  }
  if (type === 'ssh') {
    const keys = child(node, 'host_key');
    return Array.isArray(keys) ? !keys.length : !keys;
  }
  if (type === 'shadowsocks' || type === 'shadowsocksr') {
    return ['', 'none', 'plain', 'dummy', 'table', 'rc4'].includes(String(node.method ?? node.cipher ?? '').toLowerCase());
  }
  if (type === 'vmess' && !['none', 'zero'].includes(node.security ?? node.cipher ?? '')) {
    return false;
  }
  if (type === 'vless' && node.encryption && String(node.encryption).toLowerCase() !== 'none') {
    return false;
  }
  if (!['http','vmess','vless','trojan','anytls','naive','hysteria','hysteria2','tuic','trusttunnel','shadowtls','juicity'].includes(type)) {
    return false;
  }
  const tls = node.tls;
  if (child(child(tls, 'reality'), 'enabled') === true || !!child(node, 'reality-opts')) {
    return false;
  }
  const implicit = !!node.name && ['trojan', 'anytls', 'tuic', 'hysteria', 'hysteria2'].includes(type);
  const pinned = ['certificate_sha256', 'certificate_public_key_sha256'].some((key: string): boolean => {
    const pin = child(tls, key);
    return (typeof pin === 'string' || Array.isArray(pin)) && pin.length > 0;
  });
  return (!implicit && tls !== true && child(tls, 'enabled') !== true) ||
    (!pinned && (child(tls, 'insecure') === true || child(node, 'skip-cert-verify') === true));
}

function detours(value: Object, names: string[]): void {
  if (!value || typeof value !== 'object') {
    return;
  }
  const data = value as Record<string, Object>;
  for (const key of Object.keys(data)) {
    const field = data[key];
    if ((key === 'detour' || key === 'dialer-proxy') && typeof field === 'string' && field) {
      names.push(field);
    } else if (field && typeof field === 'object') {
      detours(field, names);
    }
  }
}

interface JsonProfile {
  outbounds?: JsonNode[];
  proxies?: JsonNode[];
  endpoints?: JsonNode[];
}

function clashGroups(profile?: Object): JsonNode[] {
  if (!profile) {
    return [];
  }
  const groups = (profile as Record<string, Object>)['proxy-groups'];
  return Array.isArray(groups) ? groups as JsonNode[] : [];
}

export interface EditableNode {
  index: number;
  name: string;
  protocol: string;
  host: string;
  port: string;
  text: string;
}

export function detailDate(timestamp: number): string {
  const d = new Date(timestamp);
  if (!timestamp || !Number.isFinite(d.getTime())) {
    return '—';
  }
  return d.getFullYear() + '/' + (d.getMonth() + 1) + '/' + d.getDate() + ' ' +
    d.getHours().toString().padStart(2, '0') + ':' + d.getMinutes().toString().padStart(2, '0');
}

export function detailInterval(hours: number, server: number): string {
  if (hours < 0) {
    return '已关闭';
  }
  if (hours === 0) {
    return server > 0 ? '自动 · ' + detailInterval(server, 0) : '自动 · 服务端未指定周期';
  }
  const days = Math.floor(hours / 24);
  const rest = hours % 24;
  if (!days) {
    return rest + ' 小时';
  }
  return days + ' 天' + (rest ? ' ' + rest + ' 小时' : '');
}

export function formatProfileJson(text: string): string {
  if (!/^\s*[\[{]/.test(text)) {
    throw new Error('仅 JSON 配置支持格式化');
  }
  try {
    const value = JSON.parse(text) as Object;
    return JSON.stringify(value, null, 2);
  } catch {
    throw new Error('JSON 格式有误，请检查后再试');
  }
}

function plainLabel(text: string): string {
  const label = text.trim();
  return /:\/\/|[\n\r@]/.test(label) || label.length > 128 ? '' : label;
}

function uriName(line: string): string {
  const hash = line.indexOf('#');
  if (hash > 0) {
    try {
      return plainLabel(decodeURIComponent(line.slice(hash + 1)));
    } catch {
      return '';
    }
  }
  return '';
}

const LINK = /^[a-z][\w+.-]*:\/\/[^\s]+$/i;

function asNode(text: string): JsonNode {
  if (!/^\s*\{/.test(text)) {
    throw new Error('节点应为 JSON 对象');
  }
  try {
    return JSON.parse(text) as JsonNode;
  } catch {
    throw new Error('节点 JSON 格式有误');
  }
}

// Match the upstream editor's tag repair for selectors, URL tests and nested
// detours. Do not retarget a tag if another entry with the same name remains.
function retargetDetours(data: Object, changed: Map<string, string>): void {
  if (!data || typeof data !== 'object') {
    return;
  }
  const node = data as Record<string, Object | undefined>;
  for (const key of ['detour', 'dialer-proxy']) {
    const detour = node[key];
    if (typeof detour === 'string' && changed.has(detour)) {
      node[key] = changed.get(detour) || undefined;
    }
  }
  for (const name of Object.keys(node)) {
    const child = node[name];
    if (child && typeof child === 'object') {
      retargetDetours(child, changed);
    }
  }
}

function retarget(nodes: JsonNode[], changed: Map<string, string>, clash: boolean): void {
  for (const node of nodes) {
    if (!node || typeof node !== 'object') {
      continue;
    }
    const list = clash ? node.proxies : node.outbounds;
    if (Array.isArray(list)) {
      const members = Array.from(new Set<string>(list.map((name: string): string => changed.get(name) ?? name)
        .filter((name: string): boolean => name !== '')));
      if (clash) {
        node.proxies = members;
      } else {
        node.outbounds = members;
      }
    }
    if (!clash) {
      if (node.default && changed.has(node.default)) {
        node.default = changed.get(node.default) || undefined;
      }
    }
    retargetDetours(node, changed);
  }
}

export class ProfileDocument {
  private root: JsonProfile | undefined;
  private nodes: JsonNode[] = [];
  private arrayRoot: boolean = false;
  private lines: string[] = [];
  private eol: string = '\n';
  private clash: boolean = false;
  private original: string;
  private encoded: string = '';
  readonly rows: EditableNode[] = [];
  readonly duplicateIndices: number[] = [];
  readonly duplicates: Map<number, number> = new Map<number, number>();
  readonly unsafe: number[] = [];
  readonly unreadable: number[] = [];

  constructor(text: string) {
    this.original = text;
    // Large profiles remain available through the raw editor. Do not inflate
    // thousands of transport objects and the UI tree on every keystroke.
    if (text.length > 1024 * 1024) {
      return;
    }
    if (text.length >= 12 && /^[\da-z+/_=\r\n-]+$/i.test(text.trim())) {
      try {
        const decoded = decodeNodeData(text.trim());
        if (/^\s*(?:[\[{]|#|[a-z][\w+.-]*:\/\/)/i.test(decoded)) {
          this.encoded = text.trim();
          text = decoded;
        }
      } catch {
        return;
      }
    }
    const seen = new Set<string>();
    const identities = new Map<string, number>();
    if (/^\s*[\[{]/.test(text)) {
      try {
        if (/^\s*\[/.test(text)) {
          this.nodes = JSON.parse(text) as JsonNode[];
          this.arrayRoot = true;
        } else {
          this.root = JSON.parse(text) as JsonProfile;
          this.clash = !Array.isArray(this.root.outbounds) && Array.isArray(this.root.proxies);
          const nodes = this.clash ? this.root.proxies : this.root.outbounds;
          if (!Array.isArray(nodes) && !Array.isArray(this.root.endpoints)) {
            return;
          }
          this.nodes = (nodes ?? []).concat(this.clash ? [] : (this.root.endpoints ?? []));
        }
        for (let i = 0; i < this.nodes.length; i++) {
          const n = this.nodes[i];
          if (!n || typeof n !== 'object' || Array.isArray(n) || typeof n.type !== 'string' || !n.type) {
            this.unreadable.push(i);
            this.rows.push({ index: i, name: '', protocol: '不可读', host: '', port: '', text: JSON.stringify(n) });
            continue;
          }
          if (GROUP_TYPES.includes(n.type)) {
            continue;
          }
          const protocol = canonicalProtocol(n.type);
          if (!PROTOCOLS.includes(protocol) && !STRUCTURED.includes(protocol) && !ENDPOINT_TYPES.includes(protocol)) {
            this.unreadable.push(i);
          } else {
            const key = signature(n, this.clash ? 'name' : 'tag');
            const first = identities.get(key);
            if (first !== undefined) {
              this.duplicates.set(i, first);
            } else {
              identities.set(key, i);
            }
            if (insecure(n)) {
              this.unsafe.push(i);
            }
          }
          const port = this.clash ? n.port : n.server_port;
          const name = this.clash ? n.name : n.tag;
          const item: EditableNode = {
            index: i, name: typeof name === 'string' ? plainLabel(name) : '', protocol: n.type,
            host: typeof n.server === 'string' ? n.server : '', port: typeof port === 'number' ? port.toString() : '',
            text: JSON.stringify(n, null, 2)
          };
          this.rows.push(item);
          if (seen.has(item.text)) {
            this.duplicateIndices.push(i);
          }
          seen.add(item.text);
        }
      } catch {
        this.rows.length = 0;
        this.duplicateIndices.length = 0;
      }
    } else {
      this.eol = text.includes('\r\n') ? '\r\n' : '\n';
      this.lines = text.split(this.eol);
      for (let i = 0; i < this.lines.length; i++) {
        const line = this.lines[i].trim();
        if (!line || line.startsWith('#') || line.startsWith('//')) {
          continue;
        }
        if (!LINK.test(line)) {
          this.rows.length = 0;
          this.duplicateIndices.length = 0;
          return;
        }
        this.rows.push({ index: i, name: uriName(line), protocol: line.split(':')[0], host: '', port: '', text: line });
        const key = line.split('#')[0];
        const first = identities.get(key);
        if (first !== undefined) {
          this.duplicates.set(i, first);
        } else {
          identities.set(key, i);
        }
        try {
          const type = canonicalProtocol(line.split(':')[0]);
        if (['ssh', 'mieru', 'mierus', 'juicity'].includes(type)) {
          // The core validates these URIs. Keep raw editing lossless for
          // provider-specific fields, including repeated port bindings.
          if (type === 'ssh' && !/[?&]hk=[^&#]+/.test(line)) {
            this.unsafe.push(i);
          }
        } else if (!PROTOCOLS.includes(type)) {
            this.unreadable.push(i);
          } else {
            const values = new ProtocolLink(type, line).values;
            const mode = values.get('q.security') ?? values.get('q.tls') ?? '';
            const enabled = ['tls', 'reality', '1', 'true'].includes(mode) ||
              /^(https|trojan|hysteria2?|hy2|tuic|anytls):/i.test(line);
            const tls: Record<string, Object> = { 'enabled': enabled, 'insecure': mode !== 'reality' &&
              ['1', 'true'].includes(values.get('q.insecure') ?? '') };
            if (insecure({ type, tls, security: values.get('q.scy'), method: values.get('method'),
              encryption: values.get('q.encryption') })) {
              this.unsafe.push(i);
            }
          }
        } catch {
          this.unreadable.push(i);
        }
        if (seen.has(line)) {
          this.duplicateIndices.push(i);
        }
        seen.add(line);
      }
    }
  }

  get json(): boolean {
    return this.arrayRoot || this.root !== undefined;
  }

  get format(): string {
    return this.clash ? 'clash' : (this.json ? 'json' : 'link');
  }

  private output(text: string): string {
    return this.encoded ? encodeNodeData(text, this.encoded) : text;
  }

  private label(n: JsonNode): string {
    const tag = this.clash ? n?.name : n?.tag;
    return typeof tag === 'string' ? tag : '';
  }

  private names(): Map<string, number> {
    const result = new Map<string, number>();
    this.nodes.forEach((item: JsonNode, i: number): void => {
      const tag = this.label(item);
      if (tag && !result.has(tag)) {
        result.set(tag, i);
      }
    });
    return result;
  }

  // Only remove nodes whose dependants can still dial. A kept group retains
  // a member even if the user selected every problem category.
  removals(duplicate: boolean, unsafe: boolean, unreadable: boolean): number[] {
    const remove = new Set<number>(duplicate ? Array.from(this.duplicates.keys()) : []);
    for (const i of (unsafe ? this.unsafe : []).concat(unreadable ? this.unreadable : [])) {
      remove.add(i);
    }
    const names = this.names();
    const resolve = (tag: string): number => {
      const i = names.get(tag) ?? -1;
      const first = this.duplicates.get(i);
      return remove.has(i) && first !== undefined && this.label(this.nodes[first]) ? first : i;
    };
    const retained = this.nodes.concat(clashGroups(this.root)).filter((_n: JsonNode, i: number): boolean => !remove.has(i));
    const keep = (tag: string): void => {
      const index = resolve(tag);
      if (remove.delete(index)) {
        retained.push(this.nodes[index]);
      }
    };
    for (let i = 0; i < retained.length; i++) {
      const node = retained[i];
      if (!node) {
        continue;
      }
      const dependencies: string[] = [];
      detours(node, dependencies);
      dependencies.forEach(keep);
      const list = this.clash ? node.proxies : node.outbounds;
      if (Array.isArray(list) && list.length && list.every((name: string): boolean => remove.has(resolve(name)))) {
        keep(list[0]);
      }
    }
    return Array.from(remove);
  }

  // Build a portable profile without subscription URLs, rules, auth headers
  // or unrelated nodes. The input is never modified.
  single(row: EditableNode): string {
    if (!this.rows.some((entry: EditableNode): boolean => entry.index === row.index && entry.text === row.text)) {
      throw new Error('节点已改变，请重新选择');
    }
    if (!this.json) {
      return row.text;
    }
    const names = this.names();
    const seen = new Set<number>();
    const pending: number[] = [row.index];
    const groups = this.clash ? clashGroups(this.root) : [];
    groups.forEach((group: JsonNode, index: number): void => {
      const tag = this.label(group);
      if (tag && !names.has(tag)) {
        names.set(tag, this.nodes.length + index);
      }
    });
    const selectedGroups: JsonNode[] = [];
    const outbounds: JsonNode[] = [];
    const endpoints: JsonNode[] = [];
    for (let i = 0; i < pending.length; i++) {
      const at = pending[i];
      if (seen.has(at)) {
        continue;
      }
      seen.add(at);
      const isGroup = at >= this.nodes.length;
      const n = isGroup ? groups[at - this.nodes.length] : this.nodes[at];
      if (!n || !n.type) {
        throw new Error('无法读取节点');
      }
      const item = asNode(JSON.stringify(n));
      item.domain_resolver = undefined;
      if (item.detour && !names.has(item.detour) && item.detour.includes('§hide§')) {
        item.detour = undefined;
      }
      const required: string[] = [];
      detours(item, required);
      if (Array.isArray(item.outbounds)) {
        required.push(...item.outbounds);
      }
      if (isGroup) {
        // Named providers live outside the portable profile and may contain
        // subscription URLs. A group requiring one cannot be shared safely.
        if (!Array.isArray(item.proxies) || child(item, 'use')) {
          throw new Error('分组依赖外部订阅，无法单独导出');
        }
        required.push(...item.proxies);
      }
      for (const name of required) {
        const member = names.get(name);
        if (member === undefined) {
          if (this.clash && ['DIRECT', 'REJECT', 'REJECT-DROP', 'PASS'].includes(name)) {
            continue;
          }
          throw new Error('缺少依赖节点，无法单独导出');
        }
        pending.push(member);
      }
      if (isGroup) {
        selectedGroups.push(item);
      } else if (this.root?.endpoints?.includes(n)) {
        endpoints.push(item);
      } else {
        outbounds.push(item);
      }
    }
    const result: Record<string, JsonNode[]> = {};
    result[this.clash ? 'proxies' : 'outbounds'] = outbounds;
    if (selectedGroups.length) {
      result['proxy-groups'] = selectedGroups;
    }
    if (endpoints.length) {
      result['endpoints'] = endpoints;
    }
    return JSON.stringify(result, null, 2);
  }

  append(incoming: ProfileDocument): string {
    if (!incoming.rows.length || this.format !== incoming.format) {
      throw new Error('没有可追加的同格式节点');
    }
    if (!this.json) {
      return this.output(this.lines.concat(incoming.rows.map((row: EditableNode): string => row.text)).join(this.eol));
    }
    const used = new Set<string>(Array.from(this.names().keys()));
    for (const group of clashGroups(this.root)) {
      used.add(group.name ?? '');
    }
    const changed = new Map<string, string>();
    const added: JsonNode[] = [];
    for (const row of incoming.rows) {
      const item = incoming.nodes[row.index];
      if (!item || !item.type) {
        continue;
      }
      const copy = asNode(row.text);
      const old = this.label(item);
      const base = old || item.type;
      let name = base;
      let suffix = 1;
      while (used.has(name)) {
        name = base + ' (' + (++suffix) + ')';
      }
      used.add(name);
      if (old && !changed.has(old)) {
        changed.set(old, name);
      }
      if (this.clash) {
        copy.name = name;
      } else {
        copy.tag = name;
      }
      added.push(copy);
    }
    if (!added.length) {
      throw new Error('没有可添加的节点');
    }
    retarget(added, changed, this.clash);
    return this.writeNodes(new Map<string, string>(), (nodes: JsonNode[]): JsonNode[] => nodes.concat(added));
  }

  duplicate(row: EditableNode): string {
    if (!this.json) {
      const name = encodeURIComponent((row.name || row.protocol) + ' · 副本');
      return this.replace(-1, row.text.split('#')[0] + '#' + name);
    }
    const next = asNode(row.text);
    const used = this.names();
    const base = this.label(next) || row.protocol;
    let i = 2;
    while (used.has(base + ' (' + i + ')')) {
      i++;
    }
    const name = base + ' (' + i + ')';
    if (this.clash) {
      next.name = name;
    } else {
      next.tag = name;
    }
    return this.writeNodes(new Map<string, string>(), (nodes: JsonNode[]): JsonNode[] => {
      nodes.splice(row.index + 1, 0, next);
      return nodes;
    });
  }

  filter(key: string): EditableNode[] {
    const term = key.trim().toLowerCase();
    return !term ? this.rows : this.rows.filter((row: EditableNode): boolean =>
      row.name.toLowerCase().includes(term) || row.protocol.toLowerCase().includes(term));
  }

  private writeNodes(changed: Map<string, string>, edit: (items: JsonNode[]) => JsonNode[]): string {
    // Apply each operation to an isolated parse, never mutate the backing
    // rows while fixing references or if serialization subsequently fails.
    const raw = this.encoded ? decodeNodeData(this.encoded) : this.original;
    const profile: JsonProfile = this.arrayRoot ? {} : JSON.parse(raw) as JsonProfile;
    const previous = this.arrayRoot ? JSON.parse(raw) as JsonNode[] :
      (this.clash ? profile.proxies ?? [] : (profile.outbounds ?? []).concat(profile.endpoints ?? []));
    const endpoints = new Set<JsonNode>(profile.endpoints ?? []);
    const nodes = edit(previous);
    if (changed.size > 0) {
      for (const n of nodes) {
        const name = this.clash ? n?.name : n?.tag;
        if (name) {
          changed.delete(name);
        }
      }
    }
    if (this.clash) {
      profile.proxies = nodes;
      if (changed.size) {
        retarget(clashGroups(profile).concat(nodes), changed, true);
      }
    } else {
      const isEnd = (n: JsonNode): boolean => endpoints.has(n) ||
        (!!n && ENDPOINT_TYPES.includes(n.type ?? '') && !(profile.outbounds ?? []).includes(n));
      const ordinary = nodes.filter((n: JsonNode): boolean => !isEnd(n));
      const ends = nodes.filter(isEnd);
      if (profile.outbounds || ordinary.length) {
        profile.outbounds = ordinary;
      }
      if (profile.endpoints || ends.length) {
        profile.endpoints = ends;
      }
      if (changed.size) {
        retarget(nodes, changed, false);
      }
    }
    return this.output(JSON.stringify(this.arrayRoot ? nodes : profile, null, 2));
  }

  replace(index: number, value: string): string {
    const text = value.trim();
    if (index !== -1 && !this.rows.some((n: EditableNode): boolean => n.index === index)) {
      throw new Error('节点已改变，请重新选择');
    }
    if (this.json) {
      const replacement = asNode(text);
      if (typeof replacement.type !== 'string' || !replacement.type.trim()) {
        throw new Error('请填写节点类型 type');
      }
      const tag = this.clash ? replacement.name : replacement.tag;
      const old = index >= 0 ? this.label(this.nodes[index]) : undefined;
      const names = this.nodes.concat(this.clash ? clashGroups(this.root) : (this.root?.endpoints ?? []));
      if (typeof tag === 'string' && tag && tag !== old && names.some((n: JsonNode): boolean =>
        !!n && (this.clash ? n.name : n.tag) === tag)) {
        throw new Error('节点名称已存在，请换一个名称');
      }
      const changed = new Map<string, string>();
      if (old && old !== tag) {
        changed.set(old, tag ?? '');
      }
      return this.writeNodes(changed, (next: JsonNode[]): JsonNode[] => {
        next[index < 0 ? next.length : index] = replacement;
        return next;
      });
    }
    if (!LINK.test(text)) {
      throw new Error('请输入单个节点链接');
    }
    const next = this.lines.slice();
    next[index < 0 ? next.length : index] = text;
    return this.output(next.join(this.eol));
  }

  remove(indices: number[], merge: boolean = false): string {
    const removed = new Set<number>(indices);
    if (!removed.size) {
      return this.original;
    }
    if (!this.rows.some((row: EditableNode): boolean => !removed.has(row.index))) {
      throw new Error('请至少保留一个节点');
    }
    if (this.json) {
      const changed = new Map<string, string>();
      return this.writeNodes(changed, (all: JsonNode[]): JsonNode[] =>
        all.filter((n: JsonNode, i: number): boolean => {
          const name = this.clash ? n?.name : n?.tag;
          if (removed.has(i) && name) {
            const first = merge ? this.duplicates.get(i) : undefined;
            const survivor = first !== undefined && !removed.has(first) ? all[first] : undefined;
            changed.set(name, (this.clash ? survivor?.name : survivor?.tag) ?? '');
          }
          return !removed.has(i);
        }));
    }
    return this.output(this.lines.filter((_line: string, i: number): boolean => !removed.has(i)).join(this.eol));
  }
}
