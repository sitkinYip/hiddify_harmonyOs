import { util } from '@kit.ArkTS';
import { ProtocolField, PROTOCOLS, SCHEMA } from './ProtocolSchema';

export function decodeNodeData(raw: string): string {
  const value = raw.replace(/[\r\n]/g, '').replace(/-/g, '+').replace(/_/g, '/');
  if (!/^[a-zA-Z0-9+/]+=*$/.test(value)) {
    throw new Error('无法读取节点编码');
  }
  const bytes = new util.Base64Helper().decodeSync(value + '='.repeat((4 - value.length % 4) % 4));
  const text = util.TextDecoder.create('utf-8').decodeToString(bytes);
  if (text.includes('\uFFFD')) {
    throw new Error('节点内容不是 UTF-8');
  }
  return text;
}

export function encodeNodeData(text: string, example: string): string {
  const bytes = util.TextEncoder.create('utf-8').encodeInto(text);
  const data = new util.Base64Helper().encodeToStringSync(bytes);
  const padded = example.endsWith('=') ? data : data.replace(/=+$/, '');
  return /[-_]/.test(example) ? padded.replace(/\+/g, '-').replace(/\//g, '_') : padded;
}

export function canonicalProtocol(value: string): string {
  const protocol = value.toLowerCase();
  if (protocol === 'ss') {
    return 'shadowsocks';
  }
  if (protocol === 'hy2') {
    return 'hysteria2';
  }
  if (protocol === 'https') {
    return 'http';
  }
  return /^socks(4a?|5h?)$/.test(protocol) ? 'socks' : protocol;
}

function scheme(protocol: string): string {
  return protocol === 'shadowsocks' ? 'ss' : protocol;
}

const QUERY_FIELDS: Record<string, string[]> = {
  'socks': ['v'],
  'http': ['tls', 'sni', 'insecure', 'path'],
  'shadowsocks': ['plugin'],
  'trojan': [],
  'vless': ['flow', 'encryption', 'packetEncoding'],
  'vmess': ['scy', 'aid', 'packetEncoding'],
  'hysteria': ['auth', 'upmbps', 'downmbps', 'obfs', 'alpn', 'peer', 'insecure'],
  'hysteria2': ['obfs', 'obfs-password', 'sni', 'insecure', 'ech'],
  'tuic': ['congestion_control', 'udp_relay_mode', 'alpn', 'sni', 'insecure', 'ech'],
  'anytls': ['sni', 'insecure', 'fp'],
  'snell': ['version', 'userkey', 'reuse', 'mode', 'obfs', 'obfs-host']
};
const STREAM_FIELDS: string[] = ['type', 'host', 'path', 'serviceName', 'mode', 'headerType',
  'security', 'sni', 'fp', 'alpn', 'insecure', 'pbk', 'sid', 'ech', 'pcs', 'cipherSuites',
  'muxType', 'muxMaxC', 'muxSMax', 'mux', 'muxPad', 'muxUp', 'muxDown', 'fragment'];
const VM_KEYS: Record<string, string> = {
  'tag': 'ps', 'server': 'add', 'server_port': 'port', 'uuid': 'id',
  'q.type': 'net', 'q.headerType': 'type', 'q.security': 'tls'
};

function queryKey(key: string): string {
  return key.replace(/[_-]/g, '').toLowerCase();
}

function linkField(name: string): ProtocolField {
  const n = ['aid', 'upmbps', 'downmbps', 'muxMaxC', 'muxSMax', 'mux', 'muxUp', 'muxDown'].includes(name);
  const field: ProtocolField = { key: 'q.' + name, kind: n ? 'number' : 'text' };
  if (name === 'security') {
    field.options = ['none', 'tls', 'reality'];
  } else if (name === 'insecure' || name === 'reuse' || name === 'muxPad') {
    field.kind = 'switch';
  } else if (name === 'type') {
    field.options = ['tcp', 'ws', 'http', 'httpupgrade', 'grpc', 'xhttp', 'quic', 'kcp'];
  } else if (name === 'v') {
    field.options = ['4', '4a', '5'];
  } else if (name === 'muxType') {
    field.options = ['h2mux', 'smux', 'yamux', 'rmux'];
  } else if (name === 'scy') {
    field.options = SCHEMA['vmess'].find((f: ProtocolField): boolean => f.key === 'security')?.options;
  }
  return field;
}

function aliases(name: string, protocol: string): string[] {
  if (name === 'insecure' && !['hysteria', 'hysteria2', 'http'].includes(protocol)) {
    return ['insecure', 'allowinsecure'];
  }
  if (name === 'v') {
    return ['v', 'ver', 'version'];
  }
  if (name === 'type') {
    return ['type', 'net'];
  }
  if (name === 'security') {
    return ['security', 'tls'];
  }
  if (name === 'peer' || (name === 'sni' && protocol === 'anytls')) {
    return ['peer', 'sni'];
  }
  if (name === 'sni' && protocol === 'hysteria2') {
    return ['sni', 'hostname'];
  }
  if (name === 'obfs' && protocol === 'hysteria') {
    return ['obfsparam', 'obfspassword', 'obfs'];
  }
  return [queryKey(name)];
}

function decodeQuery(text: string): string {
  return decodeURIComponent(text.replace(/\+/g, ' '));
}

function queryName(part: string): string {
  return queryKey(decodeQuery(part.split('=')[0]));
}

function firstCredential(protocol: string): string {
  if (['vless', 'vmess', 'tuic'].includes(protocol)) {
    return 'uuid';
  }
  if (['socks', 'http'].includes(protocol)) {
    return 'username';
  }
  if (protocol === 'shadowsocks') {
    return 'method';
  }
  return protocol === 'snell' ? 'psk' : 'password';
}

// Only re-encode changed components. In particular leave unknown query items,
// duplicate parameters, escaped paths and the original authority intact.
export class ProtocolLink {
  readonly values: Map<string, string> = new Map<string, string>();
  readonly fields: ProtocolField[] = [];
  readonly protocol: string;
  private prefix: string = '';
  private userInfo: string = '';
  private address: string = '';
  private path: string = '';
  private query: string[] = [];
  private hash: string = '';
  private vmess: Record<string, Object> | undefined;
  private legacy: string = '';
  private first: string;
  private pair: boolean;

  constructor(protocol: string, raw: string) {
    this.protocol = protocol;
    this.first = firstCredential(protocol);
    this.pair = ['shadowsocks', 'socks', 'http', 'tuic'].includes(protocol);
    if (!PROTOCOLS.includes(protocol)) {
      return;
    }
    const keys = ['tag', 'server', 'server_port'];
    if (protocol !== 'hysteria') {
      keys.push(this.first);
      if (this.pair) {
        keys.push('password');
      }
    }
    for (const field of SCHEMA[protocol]) {
      if (field.key === 'server_port' && ['hysteria', 'hysteria2'].includes(protocol)) {
        this.fields.push({ key: 'server_port', kind: 'text' });
      } else if (keys.includes(field.key)) {
        this.fields.push(field);
      }
    }
    const queryKeys = QUERY_FIELDS[protocol].slice();
    if (['vless', 'vmess', 'trojan'].includes(protocol)) {
      queryKeys.push(...STREAM_FIELDS);
    }
    this.fields.push(...queryKeys.map(linkField));
    if (raw) {
      this.read(raw);
    } else {
      this.prefix = scheme(protocol) + '://';
    }
  }

  private read(raw: string): void {
    const split = raw.indexOf('://') + 3;
    this.prefix = raw.slice(0, split);
    let body = raw.slice(split);
    const hash = body.indexOf('#');
    if (hash >= 0) {
      this.hash = body.slice(hash);
      body = body.slice(0, hash);
      this.values.set('tag', decodeURIComponent(this.hash.slice(1)));
    }
    const query = body.indexOf('?');
    if (query >= 0) {
      this.query = body.slice(query + 1).split('&');
      body = body.slice(0, query);
    }
    if (!body.includes('@') && this.protocol === 'vmess') {
      this.readVMess(body);
      return;
    }
    if (!body.includes('@') && this.protocol === 'shadowsocks') {
      this.legacy = body.replace(/\/$/, '');
      body = decodeNodeData(this.legacy);
    }
    const at = body.lastIndexOf('@');
    this.userInfo = body.slice(0, at + 1);
    const host = body.slice(at + 1).match(/^(\[[^\]]+\]|[^:/]+)(?::([\d,:-]+))?(\/.*)?$/);
    if (!host || (!host[2] && ['http', 'socks', 'shadowsocks'].includes(this.protocol))) {
      throw new Error('无法读取服务器地址');
    }
    this.address = host[1] + (host[2] ? ':' + host[2] : '');
    this.path = host[3] ?? '';
    this.values.set('server', host[1].replace(/^\[|\]$/g, ''));
    this.values.set('server_port', host[2] || '443');
    const info = this.userInfo.slice(0, -1);
    let user = this.legacy ? info : decodeURIComponent(info);
    if (this.protocol === 'shadowsocks' && !user.includes(':') && user !== 'none') {
      user = decodeNodeData(user);
    }
    if (this.pair && user.includes(':')) {
      const colon = user.indexOf(':');
      this.values.set(this.first, user.slice(0, colon));
      this.values.set('password', user.slice(colon + 1));
    } else {
      this.values.set(this.first, user);
    }
    for (const field of this.fields) {
      const key = field.key;
      if (!key.startsWith('q.')) {
        continue;
      }
      const names = aliases(key.slice(2), this.protocol);
      for (const part of this.query) {
        if (part.includes('=') && names.includes(queryName(part))) {
          this.values.set(key, decodeQuery(part.slice(part.indexOf('=') + 1)));
          break;
        }
      }
    }
    if (this.protocol === 'snell' && this.query.some((p: string): boolean => queryName(p) === 'psk')) {
      // In multi-user links the username is the user key, not the PSK.
      this.first = 'userkey';
      this.values.set('userkey', user);
      const psk = this.query.find((p: string): boolean => queryName(p) === 'psk') ?? '';
      this.values.set('psk', decodeQuery(psk.slice(psk.indexOf('=') + 1)));
      this.fields.push({ key: 'userkey', kind: 'text' });
    }
  }

  private vmKey(key: string): string {
    return VM_KEYS[key] ?? key.slice(2);
  }

  private readVMess(body: string): void {
    this.address = decodeURIComponent(body);
    const data = JSON.parse(decodeNodeData(this.address)) as Record<string, Object>;
    if (!data || typeof data !== 'object' || Array.isArray(data)) {
      throw new Error('无法读取 VMess 配置');
    }
    this.vmess = data;
    for (const field of this.fields) {
      const value = data[this.vmKey(field.key)];
      if (value !== undefined && value !== null && value !== '') {
        this.values.set(field.key, String(value));
      }
    }
  }

  private writeVMess(changes: Map<string, string>): string {
    const data: Record<string, Object | undefined> = {};
    if (this.vmess) {
      for (const name of Object.keys(this.vmess)) {
        data[name] = this.vmess[name];
      }
    }
    changes.forEach((value: string, key: string): void => {
      const name = this.vmKey(key);
      data[name] = !value ? undefined : (typeof data[name] === 'number' ? Number(value) : value);
    });
    return encodeNodeData(JSON.stringify(data), this.address);
  }

  serialize(changes: Map<string, string>): string {
    const get = (key: string): string => changes.get(key) ?? this.values.get(key) ?? '';
    const hash = changes.has('tag') ? (get('tag') ? '#' + encodeURIComponent(get('tag')) : '') : this.hash;
    const params = this.query.slice();
    const suffix = (): string => (params.length ? '?' + params.join('&') : '') + hash;
    if (this.vmess) {
      return this.prefix + this.writeVMess(changes) + suffix();
    }
    let user = this.userInfo;
    let address = this.address;
    let changed = false;
    if (changes.has(this.first) || (this.pair && changes.has('password'))) {
      const first = get(this.first);
      const second = this.pair ? get('password') : '';
      if (this.protocol === 'shadowsocks' && !this.legacy) {
        user = encodeNodeData(first + ':' + second, '-') + '@';
      } else if (this.legacy) {
        user = first + ':' + second + '@';
      } else {
        user = (first || second) ? encodeURIComponent(first) + (second ? ':' + encodeURIComponent(second) : '') + '@' : '';
      }
      changed = true;
    }
    if (changes.has('server') || changes.has('server_port')) {
      const host = get('server');
      address = (host.includes(':') ? '[' + host + ']' : host) + ':' + get('server_port');
      changed = true;
    }
    changes.forEach((value: string, key: string): void => {
      if (!key.startsWith('q.') && !(key === 'psk' && this.first === 'userkey')) {
        return;
      }
      const name = key === 'psk' ? key : key.slice(2);
      const names = aliases(name, this.protocol);
      for (let i = params.length - 1; i >= 0; --i) {
        if (names.includes(queryName(params[i]))) {
          params.splice(i, 1);
        }
      }
      if (value) {
        params.push(name + '=' + encodeURIComponent(value));
      }
    });
    const body = user + address + this.path;
    const authority = this.legacy ? (changed ? encodeNodeData(body, this.legacy) : this.legacy) : body;
    return this.prefix + authority + suffix();
  }
}
