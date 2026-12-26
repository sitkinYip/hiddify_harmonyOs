import { decodeNodeData, encodeNodeData } from './ProtocolLink';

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
  const detour = node['detour'];
  if (typeof detour === 'string' && changed.has(detour)) {
    node['detour'] = changed.get(detour) || undefined;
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
      const members = list.map((name: string): string => changed.get(name) ?? name).filter((name: string): boolean =>
        name !== '');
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
      retargetDetours(node, changed);
    }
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
    if (/^\s*[\[{]/.test(text)) {
      try {
        if (/^\s*\[/.test(text)) {
          this.nodes = JSON.parse(text) as JsonNode[];
          this.arrayRoot = true;
        } else {
          this.root = JSON.parse(text) as JsonProfile;
          this.clash = !Array.isArray(this.root.outbounds) && Array.isArray(this.root.proxies);
          const nodes = this.clash ? this.root.proxies : this.root.outbounds;
          if (!Array.isArray(nodes)) {
            return;
          }
          this.nodes = nodes;
        }
        for (let i = 0; i < this.nodes.length; i++) {
          const n = this.nodes[i];
          if (!n || typeof n !== 'object' || Array.isArray(n) || typeof n.type !== 'string') {
            continue;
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
    const previous = this.arrayRoot ? JSON.parse(raw) as JsonNode[] : (this.clash ? profile.proxies : profile.outbounds);
    if (!previous) {
      throw new Error('配置格式不支持节点编辑');
    }
    const nodes = edit(previous);
    if (changed.size > 0) {
      for (const n of nodes.concat(profile.endpoints ?? [])) {
        const name = this.clash ? n?.name : n?.tag;
        if (name) {
          changed.delete(name);
        }
      }
    }
    if (this.clash) {
      profile.proxies = nodes;
      if (changed.size) {
        retarget(clashGroups(profile), changed, true);
      }
    } else {
      profile.outbounds = nodes;
      if (changed.size) {
        retarget(nodes.concat(profile.endpoints ?? []), changed, false);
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
      const old = index >= 0 ? (this.clash ? this.nodes[index].name : this.nodes[index].tag) : undefined;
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

  remove(indices: number[]): string {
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
            changed.set(name, '');
          }
          return !removed.has(i);
        }));
    }
    return this.output(this.lines.filter((_line: string, i: number): boolean => !removed.has(i)).join(this.eol));
  }
}
