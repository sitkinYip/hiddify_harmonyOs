import { canonicalProtocol, ProtocolLink } from './ProtocolLink';
import { PROTOCOLS, ProtocolField, SCHEMA, STRUCTURED } from './ProtocolSchema';

type NodeObject = Record<string, Object | undefined>;

interface MieruBinding {
  protocol: string;
  port: number;
}

const BASICS: string[] = ['tag', 'name', 'server', 'server_port', 'port', 'uuid', 'username', 'method',
  'cipher', 'password', 'auth_str', 'auth', 'psk', 'userkey', 'version', 'security', 'flow', 'encryption',
  'alter_id', 'alterId', 'packet_encoding', 'q.flow', 'q.encryption', 'q.scy', 'q.aid', 'q.v', 'q.version',
  'q.auth', 'auth-str', 'q.packetEncoding', 'q.userkey', 'plugin', 'plugin_opts', 'plugin-opts',
  'up_mbps', 'down_mbps', 'q.upmbps', 'q.downmbps', 'up', 'down', 'congestion_control', 'q.congestion_control',
  'network', 'udp', 'address', 'private_key', 'peers', 'servers', 'auth_methods', 'data_ciphers',
  'user', 'private_key_passphrase', 'host_key', 'portBindings', 'awg'];
const MANDATORY_TLS: string[] = ['tuic', 'anytls', 'hysteria', 'hysteria2', 'shadowtls', 'trusttunnel', 'juicity'];
const ENDPOINTS: string[] = ['wireguard', 'openvpn-client', 'sstp-client', 'awg'];

function endpointFields(type: string): ProtocolField[] {
  const tag: ProtocolField = { key: 'tag', kind: 'text' };
  if (type === 'wireguard' || type === 'awg') {
    const rows: ProtocolField[] = [tag, { key: 'address', kind: 'list' }, { key: 'private_key', kind: 'text' },
      { key: 'peers', kind: 'json' }, { key: 'mtu', kind: 'number', min: 576, max: 65535 },
      { key: 'detour', kind: 'text' }];
    if (type === 'awg') {
      rows.push({ key: 'awg', kind: 'json' });
    } else {
      rows.push({ key: 'workers', kind: 'number', min: 0, max: 64 });
    }
    return rows;
  }
  const fields: ProtocolField[] = [tag, { key: 'server', kind: 'text' },
    { key: 'server_port', kind: 'number', min: 1, max: 65535 }, { key: 'username', kind: 'text' },
    { key: 'password', kind: 'text' }, { key: 'tls', kind: 'json' }, { key: 'detour', kind: 'text' }];
  if (type === 'openvpn-client') {
    fields.push({ key: 'servers', kind: 'json' }, { key: 'network', kind: 'text', options: ['udp', 'tcp'] },
      { key: 'data_ciphers', kind: 'list' });
  } else {
    fields.push({ key: 'auth_methods', kind: 'list' }, { key: 'eap_tls', kind: 'json' });
  }
  return fields;
}
const DURATION = /^(\d+(\.\d*)?|\.\d+)(ns|us|µs|μs|ms|s|m|h|d)$/;

function section(field: ProtocolField): string {
  const key = field.key;
  if (BASICS.includes(key)) {
    return '基本';
  }
  if (/^(q\.(type|host|path|serviceName|mode|headerType)|transport\.|(ws|http|xhttp|grpc|h2)-opts\.)/.test(key)) {
    if (key.startsWith('transport.download.tls.')) {
      return '下行 TLS';
    }
    return key.startsWith('transport.download.') ? '下行' : '传输';
  }
  if (/^(tls(\.|$)|servername|sni|skip-cert-verify|alpn|client-fingerprint|reality-opts\.|q\.(tls|security|sni|peer|fp|insecure|pbk|sid|ech|alpn|pcs|cipherSuites|fragment))/.test(key)) {
    if (/^tls\.(utls|reality)\./.test(key)) {
      return 'uTLS / REALITY';
    }
    if (/^tls\.(certificate|client_)/.test(key)) {
      return '证书';
    }
    return 'TLS';
  }
  if (/^(multiplex\.|q\.mux)/.test(key)) {
    return '多路复用';
  }
  if (key.startsWith('realm.')) {
    return 'Realm';
  }
  if (key.startsWith('domain_resolver.')) {
    return '域名解析';
  }
  if (SCHEMA['dial'].some((item: ProtocolField): boolean => item.key === key)) {
    return '拨号';
  }
  return '高级';
}

function clashType(protocol: string): string {
  if (protocol === 'shadowsocks') {
    return 'ss';
  }
  return protocol === 'socks' ? 'socks5' : protocol;
}

function clashFields(protocol: string): ProtocolField[] {
  const fields: ProtocolField[] = [{ key: 'name', kind: 'text' }, { key: 'server', kind: 'text' },
    { key: 'port', kind: 'number', min: 1, max: 65535 }];
  const keys: string[] = ['uuid', 'username', 'password', 'flow', 'psk', 'version'];
  for (const item of SCHEMA[protocol]) {
    if (keys.includes(item.key) && !(item.key === 'version' && protocol !== 'snell')) {
      fields.push(item);
    }
  }
  if (protocol === 'shadowsocks') {
    fields.push({ key: 'cipher', kind: 'text', options: SCHEMA[protocol].find((f: ProtocolField): boolean =>
      f.key === 'method')?.options }, { key: 'plugin', kind: 'text' }, { key: 'plugin-opts', kind: 'json' });
  } else if (protocol === 'vmess') {
    fields.push({ key: 'cipher', kind: 'text' }, { key: 'alterId', kind: 'number' });
  } else if (protocol === 'hysteria') {
    fields.push({ key: 'auth-str', kind: 'text' }, { key: 'up', kind: 'quantity' }, { key: 'down', kind: 'quantity' });
  } else if (protocol === 'hysteria2') {
    fields.push({ key: 'obfs', kind: 'text' }, { key: 'obfs-password', kind: 'text' },
      { key: 'up', kind: 'quantity' }, { key: 'down', kind: 'quantity' });
  } else if (protocol === 'tuic') {
    fields.push({ key: 'congestion-controller', kind: 'text' }, { key: 'udp-relay-mode', kind: 'text' });
  }
  fields.push({ key: 'udp', kind: 'switch' });
  if (['vmess', 'vless', 'trojan'].includes(protocol)) {
    const transports = ['tcp', 'ws', 'grpc', 'h2', 'http'];
    if (protocol !== 'trojan') {
      transports.push('xhttp');
      fields.push({ key: 'xhttp-opts.path', kind: 'text' }, { key: 'xhttp-opts.host', kind: 'text' },
        { key: 'xhttp-opts.headers', kind: 'json' }, { key: 'xhttp-opts.mode', kind: 'text' },
        { key: 'xhttp-opts.reuse-settings', kind: 'json' }, { key: 'xhttp-opts.download-settings', kind: 'json' });
    }
    fields.push({ key: 'network', kind: 'text', options: transports },
      { key: 'ws-opts.path', kind: 'text' }, { key: 'ws-opts.headers', kind: 'json' },
      { key: 'grpc-opts.grpc-service-name', kind: 'text' }, { key: 'h2-opts.host', kind: 'list' },
      { key: 'h2-opts.path', kind: 'text' }, { key: 'http-opts.path', kind: 'list' },
      { key: 'http-opts.headers', kind: 'json' });
  }
  if (['vmess', 'vless', 'socks', 'http'].includes(protocol)) {
    fields.push({ key: 'tls', kind: 'switch' });
  }
  if (!['snell', 'shadowsocks'].includes(protocol)) {
    fields.push({ key: ['vmess', 'vless'].includes(protocol) ? 'servername' : 'sni', kind: 'text' },
      { key: 'skip-cert-verify', kind: 'switch' }, { key: 'alpn', kind: 'list' },
      { key: 'client-fingerprint', kind: 'text' });
  }
  if (protocol === 'vless') {
    fields.push({ key: 'encryption', kind: 'text' },
      { key: 'reality-opts.public-key', kind: 'text' }, { key: 'reality-opts.short-id', kind: 'text' });
  }
  return fields;
}

function readValue(data: NodeObject, field: ProtocolField): string {
  let value: Object | undefined = data;
  for (const part of field.key.split('.')) {
    if (!value || typeof value !== 'object') {
      return '';
    }
    value = (value as NodeObject)[part];
  }
  if (value === undefined || value === null) {
    return '';
  }
  if (field.kind === 'list' && Array.isArray(value)) {
    return (value as string[]).join('\n');
  }
  return (field.kind === 'json' || typeof value === 'object') ? JSON.stringify(value, null, 2) : String(value);
}

function setValue(root: NodeObject, path: string, value: Object | undefined): void {
  const dot = path.indexOf('.');
  if (dot < 0) {
    root[path] = value;
    return;
  }
  const key = path.slice(0, dot);
  const previous = root[key];
  const child: NodeObject = previous && typeof previous === 'object' ? previous as NodeObject : {};
  setValue(child, path.slice(dot + 1), value);
  root[key] = Object.keys(child).some((k: string): boolean => child[k] !== undefined) ? child : undefined;
}

function isDuration(value: string): boolean {
  if (value === '0') {
    return true;
  }
  const tokens = value.match(/(?:\d+(?:\.\d*)?|\.\d+)(?:ns|us|µs|μs|ms|s|m|h|d)/g);
  return !!tokens && tokens.join('') === value && tokens.every((token: string): boolean => DURATION.test(token));
}

function typedValue(field: ProtocolField, raw: string): Object | undefined {
  const key = field.key;
  if (!raw) {
    return undefined;
  }
  if (field.kind === 'number' || (field.kind === 'quantity' && /^\d+$/.test(raw))) {
    const number = Number(raw);
    if (!/^\d+$/.test(raw) || !Number.isSafeInteger(number) || number < (field.min ?? 0) ||
      number > (field.max ?? Number.MAX_SAFE_INTEGER)) {
      throw new Error(key + ' 的数值超出范围');
    }
    return number;
  }
  if (field.kind === 'duration' && !isDuration(raw)) {
    throw new Error(key + ' 请填写带单位的时长，如 5s');
  }
  if (field.kind === 'switch') {
    return raw === 'true';
  }
  if (field.kind === 'list') {
    const list = raw.split(/\r?\n/).map((s: string): string => s.trim()).filter((s: string): boolean => s !== '');
    if (key === 'server_ports' && list.length) {
      return list.map((s: string): string => isPort(s) ? s + ':' + s : s.replace('-', ':'));
    }
    if (key === 'network' && list.some((s: string): boolean => s !== 'tcp' && s !== 'udp')) {
      throw new Error('网络类型仅支持 tcp 和 udp');
    }
    return list.length ? list : undefined;
  }
  if (field.kind === 'json') {
    try {
      const data = JSON.parse(raw) as Object;
      if (key.endsWith('headers') && (!data || typeof data !== 'object' || Array.isArray(data))) {
        throw new Error();
      }
      return data;
    } catch {
      throw new Error(key + ' 的 JSON 格式有误');
    }
  }
  return raw;
}

function normalizeObject(data: NodeObject): void {
  const udp = data['udp_over_tcp'];
  const resolver = data['domain_resolver'];
  if (typeof udp === 'boolean') {
    const value: NodeObject = { 'enabled': udp };
    data['udp_over_tcp'] = value;
  }
  if (typeof resolver === 'string') {
    const value: NodeObject = { 'server': resolver };
    data['domain_resolver'] = value;
  }
}

function isPort(value: string): boolean {
  return /^\d{1,5}$/.test(value) && Number(value) >= 1 && Number(value) <= 65535;
}

function validPortRange(value: string): boolean {
  const parts = value.split(/[:-]/);
  return parts.length <= 2 && parts.every((p: string): boolean => isPort(p)) &&
    Number(parts[0]) <= Number(parts[parts.length - 1]);
}

export class ProtocolDraft {
  private readonly format: string;
  private original: string;
  private source: NodeObject = {};
  private edits: Map<string, string> = new Map<string, string>();
  private link: ProtocolLink | undefined;
  private fields: ProtocolField[] = [];
  private kind: string = '';
  private defaults: Map<string, string> = new Map<string, string>();
  private pending: Map<string, Map<string, string>> = new Map<string, Map<string, string>>();
  readonly isNew: boolean;

  constructor(format: string = 'json', type: string = 'vless', raw: string = '') {
    this.format = format;
    this.original = raw;
    this.isNew = !raw;
    this.load(type);
  }

  get protocol(): string {
    return this.kind;
  }

  get changed(): boolean {
    if (!this.isNew) {
      return this.edits.size > 0;
    }
    return this.edits.size !== this.defaults.size ||
      this.fields.some((f: ProtocolField): boolean => this.edits.get(f.key) !== this.defaults.get(f.key));
  }

  get available(): boolean {
    return this.fields.length > 0;
  }

  protocols(): string[] {
    if (this.format === 'json') {
      return PROTOCOLS.concat(ENDPOINTS, STRUCTURED);
    }
    // Hiddify 6.2.1's clash2singbox converter has no Snell mapping.
    return PROTOCOLS.filter((name: string): boolean => this.format !== 'clash' || name !== 'snell');
  }

  private load(type: string): void {
    this.kind = canonicalProtocol(type);
    if (!this.protocols().includes(this.kind)) {
      return;
    }
    try {
      if (this.format === 'link') {
        this.link = new ProtocolLink(this.kind, this.original);
      } else {
        if (!this.original) {
          const data: NodeObject = { 'type': this.format === 'clash' ? clashType(this.kind) : this.kind };
          this.original = JSON.stringify(data);
        }
        this.source = JSON.parse(this.original) as NodeObject;
        normalizeObject(this.source);
      }
      this.refresh();
      if (this.isNew) {
        this.initialize();
        this.defaults = new Map<string, string>(this.edits);
      }
    } catch {
      this.fields = [];
    }
  }

  select(protocol: string): void {
    if (!this.isNew || !this.protocols().includes(protocol) || protocol === this.kind) {
      return;
    }
    const tag = this.value(this.nameKey());
    const server = this.value('server');
    const port = this.edits.get(this.portKey());
    const defaultPort = this.defaults.get(this.portKey());
    this.pending.set(this.kind, new Map<string, string>(this.edits));
    this.original = '';
    this.edits.clear();
    this.link = undefined;
    this.load(protocol);
    const previous = this.pending.get(protocol);
    if (previous) {
      this.edits = new Map<string, string>(previous);
      this.refresh();
    } else if (port && port !== defaultPort && isPort(port)) {
      this.set(this.portKey(), port);
    }
    this.set(this.nameKey(), tag);
    this.set('server', server);
  }

  private initialize(): void {
    const protocol = this.kind;
    if (protocol === 'wireguard' || protocol === 'awg') {
      return;
    }
    if (protocol === 'sstp-client') {
      this.set('tls', '{"enabled":true}');
    }
    this.set(this.portKey(), protocol === 'ssh' ? '22' : protocol === 'socks' ? '1080' : (protocol === 'http' ? '8080' : '443'));
    if (protocol === 'snell') {
      this.set(this.link ? 'q.version' : 'version', '4');
    } else if (protocol === 'shadowtls') {
      this.set('version', '3');
    } else if (protocol === 'shadowsocks') {
      this.set(this.format === 'clash' ? 'cipher' : 'method', 'aes-256-gcm');
    } else if (protocol === 'vmess') {
      this.set(this.link ? 'q.scy' : (this.format === 'clash' ? 'cipher' : 'security'), 'auto');
    }
    if (this.format === 'json' && (MANDATORY_TLS.includes(protocol) || protocol === 'trojan')) {
      this.set('tls.enabled', 'true');
    }
  }

  private nameKey(): string {
    return this.format === 'clash' ? 'name' : 'tag';
  }

  private portKey(): string {
    return this.format === 'clash' ? 'port' : 'server_port';
  }

  get name(): string {
    return this.value(this.nameKey()).trim();
  }

  private refresh(): void {
    if (ENDPOINTS.includes(this.kind)) {
      this.fields = endpointFields(this.kind);
      return;
    }
    if (this.link) {
      this.fields = this.link.fields;
      return;
    }
    if (this.format === 'clash') {
      this.fields = clashFields(this.kind);
      return;
    }
    const fields: ProtocolField[] = [];
    for (const field of SCHEMA[this.kind]) {
      if (field.kind !== 'group') {
        fields.push(field);
      } else {
        fields.push(...SCHEMA[field.key]);
        if (field.key === 'transport') {
          const variant = this.edits.get('transport.type') ??
            readValue(this.source, SCHEMA['transport'][0]);
          fields.push(...(SCHEMA['transport.' + variant] ?? []));
        }
      }
    }
    fields.push({ key: 'detour', kind: 'text' });
    this.fields = fields.filter((f: ProtocolField): boolean =>
      !(this.kind === 'anytls' && f.key === 'tcp_fast_open'));
  }

  private visible(field: ProtocolField): boolean {
    const key = field.key;
    if (this.kind === 'snell' && this.format === 'json') {
      const v6 = this.value('version') === '6';
      if ((v6 && key.startsWith('obfs_')) || (!v6 && key === 'mode')) {
        return false;
      }
    }
    if (this.kind === 'hysteria2' && key.startsWith('obfs.') && key !== 'obfs.type') {
      return key === 'obfs.password' ? !!this.value('obfs.type') : this.value('obfs.type') === 'gecko';
    }
    if (this.format === 'clash' && /^(ws|grpc|h2|http|xhttp)-opts\./.test(key)) {
      return key.startsWith(this.value('network') + '-opts.');
    }
    return true;
  }

  sections(): string[] {
    const keys = new Set<string>();
    for (const field of this.fields) {
      if (this.visible(field)) {
        keys.add(section(field));
      }
    }
    return ['基本', '传输', 'TLS', 'uTLS / REALITY', '证书', '多路复用', '高级', 'Realm',
      '下行', '下行 TLS', '拨号', '域名解析'].filter((key: string): boolean => keys.has(key));
  }

  items(group: string): ProtocolField[] {
    const fields = this.fields.filter((field: ProtocolField): boolean => this.visible(field) && section(field) === group);
    if (group === '基本') {
      fields.sort((a: ProtocolField, b: ProtocolField): number => BASICS.indexOf(a.key) - BASICS.indexOf(b.key));
    }
    return fields;
  }

  private initial(field: ProtocolField): string {
    const value = this.link ? (this.link.values.get(field.key) ?? '') : readValue(this.source, field);
    if (field.kind === 'switch') {
      return /^(true|1)$/i.test(value) ? 'true' : 'false';
    }
    return value;
  }

  value(key: string): string {
    const field = this.fields.find((item: ProtocolField): boolean => item.key === key);
    return field ? (this.edits.get(key) ?? this.initial(field)) : '';
  }

  set(key: string, value: string): void {
    const field = this.fields.find((item: ProtocolField): boolean => item.key === key);
    if (!field) {
      return;
    }
    if (this.initial(field) === value) {
      this.edits.delete(key);
    } else {
      this.edits.set(key, value);
    }
    if (key === 'tls.reality.enabled' && value === 'true') {
      this.set('tls.enabled', 'true');
      this.set('tls.utls.enabled', 'true');
      if (!this.value('tls.utls.fingerprint')) {
        this.set('tls.utls.fingerprint', 'chrome');
      }
      if (this.kind === 'vless' && !this.value('transport.type') && !this.value('flow')) {
        this.set('flow', 'xtls-rprx-vision');
      }
    }
    if (key === 'transport.type') {
      this.refresh();
    }
  }

  private validate(): void {
    if ((this.isNew || this.edits.has(this.nameKey())) &&
      (!this.name || this.name.length > 128 || /[\x00-\x1f\x7f@]|:\/\//.test(this.name))) {
      throw new Error('请填写有效的节点名称');
    }
    if (this.kind === 'wireguard' || this.kind === 'awg') {
      if (!this.value('private_key') || !this.value('address') || !this.value('peers')) {
        throw new Error('请填写私钥、接口地址和对端');
      }
      if (this.kind === 'awg' && !this.value('awg').trim().startsWith('{')) {
        throw new Error('请填写 AmneziaWG 参数');
      }
      return;
    }
    if (this.kind === 'openvpn-client' && !this.value('tls')) {
      throw new Error('请填写服务端证书或指纹对应的 TLS 参数');
    }
    if (this.kind === 'openvpn-client' && !this.value('server') && this.value('servers')) {
      return;
    }
    const host = this.value('server').trim().replace(/^\[|\]$/g, '');
    if (!host || /[\s\/@?#\\[\]]/.test(host) || (host.includes(':') && !/^[\da-f:.]+$/i.test(host))) {
      throw new Error('请检查服务器地址');
    }
    const port = this.value(this.portKey()).trim();
    const ranges = this.value('server_ports').trim();
    const hopping = ['hysteria', 'hysteria2'].includes(this.kind);
    if (!isPort(port) && !(this.kind === 'mieru' && !port && this.value('portBindings')) &&
      !(ENDPOINTS.includes(this.kind) && !port) && !(hopping && ((!port && ranges) ||
      (this.link && port.split(',').every((p: string): boolean => validPortRange(p)))))) {
      throw new Error('端口范围为 1–65535');
    }
    if (ranges && this.edits.has('server_ports') &&
      !ranges.split(/\r?\n/).every((s: string): boolean => !s.trim() || validPortRange(s.trim()))) {
      throw new Error('请每行填写一个端口或范围，如 4000:5000');
    }
    if (['tuic', 'vless', 'vmess', 'juicity'].includes(this.kind) && !this.value('uuid').trim()) {
      throw new Error('请填写 UUID');
    }
    if (this.kind === 'snell' && !this.value('psk')) {
      throw new Error('请填写预共享密钥');
    }
    if (this.kind === 'hysteria') {
      const up = this.value('up_mbps') || this.value('up') || this.value('q.upmbps');
      const down = this.value('down_mbps') || this.value('down') || this.value('q.downmbps');
      if (!(parseFloat(up) > 0) || !(parseFloat(down) > 0)) {
        throw new Error('Hysteria 需要填写上行和下行速率');
      }
    }
    const method = this.value(this.format === 'clash' ? 'cipher' : 'method');
    if (this.kind === 'shadowsocks' && !method) {
      throw new Error('请选择加密方式');
    }
    if (['mieru', 'trusttunnel'].includes(this.kind) && !this.value('username')) {
      throw new Error('请填写用户名');
    }
    if (this.kind === 'ssh' && !this.value('password') && !this.value('private_key')) {
      throw new Error('请填写密码或私钥');
    }
    if (this.kind === 'ssh' && !this.value('host_key').trim()) {
      throw new Error('请提供经核实的服务器主机公钥');
    }
    if (!this.value('password') && (['tuic', 'trojan', 'anytls', 'hysteria2', 'juicity', 'trusttunnel', 'mieru'].includes(this.kind) ||
      (this.kind === 'shadowtls' && Number(this.value('version')) > 1) ||
      (this.kind === 'shadowsocks' && method !== 'none'))) {
      throw new Error('请填写密码');
    }
    if (this.value('obfs.type') && !this.value('obfs.password')) {
      throw new Error('请填写混淆密码');
    }
    if (this.format === 'json' && MANDATORY_TLS.includes(this.kind) &&
      (this.isNew || this.edits.has('tls.enabled')) && this.value('tls.enabled') !== 'true') {
      throw new Error('该协议需要启用 TLS');
    }
    if (this.value('tls.reality.enabled') === 'true' && !this.value('tls.reality.public_key').trim()) {
      throw new Error('请填写 REALITY 公钥');
    }
    if (Number(this.value('tls.min_version')) > Number(this.value('tls.max_version')) && this.value('tls.max_version')) {
      throw new Error('TLS 最低版本不能高于最高版本');
    }
    if (Number(this.value('multiplex.max_streams')) > 0 && Number(this.value('multiplex.max_connections')) > 0) {
      throw new Error('最大流数和最大连接数只能设置一项');
    }
  }

  private updatedObject(): NodeObject {
    const data = JSON.parse(this.original) as NodeObject;
    if (this.edits.has('transport.type')) {
      const old = readValue(this.source, SCHEMA['transport'][0]);
      const previous = SCHEMA['transport.' + old] ?? [];
      const next = SCHEMA['transport.' + this.value('transport.type')] ?? [];
      if (!this.value('transport.type')) {
        data['transport'] = undefined;
      } else {
        for (const field of previous) {
          if (!next.some((f: ProtocolField): boolean => f.key === field.key && f.kind === field.kind)) {
            setValue(data, field.key, undefined);
          }
        }
      }
    }
    if (this.edits.has('obfs.type')) {
      if (!this.value('obfs.type')) {
        data['obfs'] = undefined;
      } else if (this.value('obfs.type') !== 'gecko') {
        setValue(data, 'obfs.min_packet_size', undefined);
        setValue(data, 'obfs.max_packet_size', undefined);
      }
    }
    if (this.kind === 'snell' && this.edits.has('version')) {
      if (this.value('version') === '6') {
        data['obfs_mode'] = undefined;
        data['obfs_host'] = undefined;
      } else {
        data['mode'] = undefined;
      }
    }
    for (const parent of ['domain_resolver', 'udp_over_tcp']) {
      if (this.fields.some((f: ProtocolField): boolean => f.key.startsWith(parent + '.') && this.edits.has(f.key))) {
        const value = this.source[parent] as NodeObject | undefined;
        if (value) {
          const copy: NodeObject = {};
          for (const name of Object.keys(value)) {
            copy[name] = value[name];
          }
          data[parent] = copy;
        }
      }
    }
    return data;
  }

  render(validate: boolean = true): string {
    if (!this.available) {
      throw new Error('请直接编辑节点原文');
    }
    if (!this.changed && !this.isNew) {
      return this.original;
    }
    if (validate) {
      this.validate();
    }
    const changes = new Map<string, string>();
    const data: NodeObject = this.link ? {} : this.updatedObject();
    for (const field of this.fields) {
      const key = field.key;
      if (!this.edits.has(key) || !this.visible(field)) {
        continue;
      }
      let value = this.value(key);
      if (key === 'server') {
        value = value.trim().replace(/^\[|\]$/g, '');
      } else if (this.link && key === 'server_port') {
        value = value.trim().replace(/:/g, '-');
      } else if ([this.nameKey(), this.portKey(), 'uuid'].includes(key)) {
        value = value.trim();
      }
      if (this.link) {
        if (field.kind === 'number' && key !== 'server_port') {
          typedValue(field, value);
        }
        changes.set(key, field.kind === 'switch' && key !== 'q.muxPad' ? (value === 'true' ? '1' : '0') : value);
      } else {
        setValue(data, key, typedValue(field, value));
      }
    }
    if (this.kind === 'mieru' && !this.value('portBindings') && data['server_port']) {
      const binding: MieruBinding = { protocol: 'TCP', port: Number(data['server_port']) };
      data['portBindings'] = [binding];
    }
    return this.link ? this.link.serialize(changes) : JSON.stringify(data, null, 2);
  }
}
