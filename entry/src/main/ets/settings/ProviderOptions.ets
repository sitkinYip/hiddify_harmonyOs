import { url } from '@kit.ArkTS';

// Stored only in encrypted settings. Directions have separate credentials and
// choices. An edit never mutates the last committed configuration.
export interface ProviderHops {
  unblocker: Record<string, string>;
  extraSecurity: Record<string, string>;
  keepServer: boolean;
}

export function copyProviderHops(source?: ProviderHops): ProviderHops {
  const result: ProviderHops = { unblocker: {}, extraSecurity: {}, keepServer: source?.keepServer ?? false };
  if (source) {
    for (const key of Object.keys(source.unblocker)) {
      result.unblocker[key] = source.unblocker[key];
    }
    for (const key of Object.keys(source.extraSecurity)) {
      result.extraSecurity[key] = source.extraSecurity[key];
    }
  }
  return result;
}

export function providerValues(data: ProviderHops, direction: string): Record<string, string> {
  return direction === 'unblocker' ? data.unblocker : data.extraSecurity;
}

export interface ProviderField {
  key: string;
  name: string;
  max?: number;
  min?: number;
  range?: number;
  toggle?: boolean;
  secret?: boolean;
  choices?: string[];
  labels?: string[];
  hint?: string;
}

export const PSIPHON_FIELDS: ProviderField[] = [
  { key: 'protocol-mode', name: '协议模式', choices: ['auto', 'direct', 'cdn', 'inproxy'],
    labels: ['自动', '直连', 'CDN', 'Conduit'] },
  { key: 'conduit-pairing-id', name: 'Conduit 配对 ID', secret: true },
  { key: 'osl-root-url', name: 'OSL 服务器列表地址', hint: '自动' },
  { key: 'beast-mode', name: '强力模式', toggle: false, hint: '连接时直接深度搜索，会增加流量和耗电。' }
];

export const WARP_FIELDS: ProviderField[] = [
  { key: 'license-key', name: 'WARP 许可密钥', secret: true },
  { key: 'endpoint', name: '端点来源', choices: ['profile', 'scan', 'custom'],
    labels: ['服务商分配', '自动查找', '自定义'] },
  { key: 'clean-ip', name: '自定义服务器', hint: 'IP 地址或域名' },
  { key: 'clean-port', name: '端口', max: 65535 },
  { key: 'mtu', name: 'MTU', min: 576, max: 1500 }
];

export const WARP_SCAN: ProviderField[] = [
  { key: 'search-noise', name: '自动匹配噪声', toggle: true },
  { key: 'max-rtt', name: '最大往返延迟（毫秒）', max: 60000 },
  { key: 'timeout', name: '超时（毫秒）', max: 60000 },
  { key: 'count', name: '候选数量', max: 256 },
  { key: 'concurrency', name: '并发数', max: 16 },
  { key: 'ports', name: '端口列表', hint: '仅限 WARP 端口，用逗号分隔' },
  { key: 'cidrs', name: '地址范围（CIDR）', hint: '仅限 WARP 预设网段，用逗号分隔' }
];

export const WARP_NOISE: ProviderField[] = [
  { key: 'noise', name: '数量', range: 128 },
  { key: 'noise-mode', name: '噪声模式', choices: ['', 'm4', 'random', 'quic', 'quic-mimic', 'dns', 'dns-cloudflare', 'sip', 'stun'],
    labels: ['自动', '标准', '随机', 'QUIC', '模拟 QUIC', 'DNS', 'Cloudflare DNS', 'SIP', 'STUN'] },
  { key: 'noise-size', name: '大小（字节）', range: 1500 },
  { key: 'noise-delay', name: '间隔（毫秒）', range: 10000 }
];

export const WARP_MASQUE: ProviderField[] = [
  { key: 'vhttp', name: 'HTTP 版本', choices: ['auto', 'h3', 'h2'], labels: ['自动', 'HTTP/3', 'HTTP/2'] },
  { key: 'server-name', name: '服务器名称' },
  { key: 'use-ipv6', name: '使用 IPv6', toggle: false },
  { key: 'udp-timeout', name: 'UDP 超时（秒）', max: 86400 },
  { key: 'udp-keepalive', name: '保活间隔（秒）', max: 86400 },
  { key: 'udp-initial-packet-size', name: '初始数据包（字节）', min: 1200, max: 1500 },
  { key: 'reconnect-delay', name: '重连延迟（秒）', max: 86400 },
  { key: 'tls-insecure', name: '跳过证书验证', toggle: false, hint: '无法验证服务器身份，可能遭遇中间人攻击。' },
  { key: 'tls-fragment', name: 'TLS 分片', toggle: false },
  { key: 'tls-fragment-fallback-delay', name: '分片回退延迟（毫秒）', max: 60000 },
  { key: 'tls-record-fragment', name: 'TLS 记录分片', toggle: false },
  { key: 'ech-enabled', name: '加密客户端问候（ECH）', toggle: false },
  { key: 'ech-config', name: 'ECH 配置' },
  { key: 'ech-query-server-name', name: 'ECH 查询服务器名' }
];

export const WARP_AWG: ProviderField[] = [
  { key: 'jc', name: '填充包数量（Jc）', max: 128 },
  { key: 'jmin', name: '最小填充（Jmin）', max: 1500 },
  { key: 'jmax', name: '最大填充（Jmax）', max: 1500 },
  { key: 's1', name: 'S1', max: 1500 }, { key: 's2', name: 'S2', max: 1500 },
  { key: 's3', name: 'S3', max: 1500 }, { key: 's4', name: 'S4', max: 1500 },
  { key: 'h1', name: 'H1' }, { key: 'h2', name: 'H2' },
  { key: 'h3', name: 'H3' }, { key: 'h4', name: 'H4' },
  { key: 'i1', name: 'I1' }, { key: 'i2', name: 'I2' }, { key: 'i3', name: 'I3' },
  { key: 'i4', name: 'I4' }, { key: 'i5', name: 'I5' }
];

const FIELDS: ProviderField[] = WARP_FIELDS.concat(PSIPHON_FIELDS, WARP_SCAN, WARP_NOISE, WARP_MASQUE, WARP_AWG);

// Android stores enum names in preferences while its core uses protocol keys.
const TUNNEL_NAMES: string[] = ['auto', 'wireguard', 'amneziaWg', 'masque'];
const TUNNEL_KEYS: string[] = ['warp_auto', 'warp', 'warp_awg', 'warp_masque'];
export const REGION_KEYS: string[] = ['', 'AT', 'AU', 'BE', 'BG', 'CA', 'CH', 'CZ', 'DE', 'DK', 'EE', 'ES',
  'FI', 'FR', 'GB', 'HR', 'HU', 'IE', 'IN', 'IT', 'JP', 'LV', 'NL', 'NO', 'PL', 'PT', 'RO', 'RS',
  'SE', 'SG', 'SK', 'US'];
const ANDROID_REGIONS: string[] = ['auto', 'austria', 'australia', 'belgium', 'bulgaria', 'canada', 'switzerland',
  'czechRepublic', 'germany', 'denmark', 'estonia', 'spain', 'finland', 'france', 'unitedKingdom', 'croatia',
  'hungary', 'ireland', 'india', 'italy', 'japan', 'latvia', 'netherlands', 'norway', 'poland', 'portugal',
  'romania', 'serbia', 'sweden', 'singapore', 'slovakia', 'unitedStates'];

export function showProviderField(key: string, entry: boolean, mode: string, values: Record<string, string>): boolean {
  switch (key) {
    case 'endpoint':
    case 'beast-mode': return entry;
    case 'conduit-pairing-id': return entry && values['protocol-mode'] === 'inproxy';
    case 'clean-ip':
    case 'clean-port': return entry && mode !== 'warp_masque' && values['endpoint'] === 'custom';
    case 'tls-fragment-fallback-delay': return values['tls-fragment'] === 'true';
    case 'ech-config':
    case 'ech-query-server-name': return values['ech-enabled'] === 'true';
    default: return true;
  }
}

function list(text: string): string[] {
  return text.trim().split(/[\s,，]+/).filter((item: string) => !!item);
}

function validProviderValue(field: ProviderField, text: string): boolean {
  if (typeof text !== 'string' || text.length > 4096 || /[\x00-\x1f\x7f]/.test(text)) {
    return false;
  }
  if (!text) {
    return true;
  }
  if (field.choices) {
    return field.choices.includes(text);
  }
  if (field.toggle !== undefined) {
    return text === 'true' || text === 'false';
  }
  if (field.max !== undefined) {
    return /^\d{1,6}$/.test(text) && (Number(text) === 0 ||
      (Number(text) >= (field.min ?? 1) && Number(text) <= field.max));
  }
  if (field.range !== undefined) {
    const parts = text.split('-').map((n: string) => Number(n));
    return /^\d{1,5}(-\d{1,5})?$/.test(text) && parts[0] <= (parts[1] ?? parts[0]) &&
      (parts[1] ?? parts[0]) <= field.range;
  }
  if (field.key === 'osl-root-url') {
    try {
      const address = url.URL.parseURL(text);
      return address.protocol === 'https:' && !!address.hostname && !address.username && !address.password &&
        !address.hash && text.length <= 2048;
    } catch {
      return false;
    }
  }
  if (field.key === 'ports' || field.key === 'cidrs') {
    const items = list(text);
    return items.length > 0 && items.length <= 64 && items.every((v: string) => field.key === 'ports' ?
      /^\d{1,5}$/.test(v) && Number(v) > 0 && Number(v) <= 65535 :
      /^[a-fA-F0-9.:]+\/\d{1,3}$/.test(v));
  }
  if (['clean-ip', 'server-name', 'ech-query-server-name'].includes(field.key)) {
    return text.length <= 253 && !['auto', 'random', 'default'].includes(text.toLowerCase()) &&
      (/^[A-Za-z0-9][A-Za-z0-9.-]*$/.test(text) || (/^[a-fA-F0-9:]+$/.test(text) && text.includes(':')));
  }
  return !field.secret || (!/\s/.test(text) && text.length <= 512);
}

export function providerIssue(data: ProviderHops, direction: string, mode: string): string {
  if (!data || typeof data.keepServer !== 'boolean') {
    return '服务商设置无效';
  }
  for (const values of [data.unblocker, data.extraSecurity]) {
    if (!values || typeof values !== 'object' || Array.isArray(values)) {
      return '服务商设置无效';
    }
    for (const key of Object.keys(values)) {
      if (key === 'region' && typeof values[key] === 'string' && /^(|[A-Z]{2})$/.test(values[key])) {
        continue;
      }
      if (key === 'tunnel' && TUNNEL_KEYS.includes(values[key])) {
        continue;
      }
      const field = FIELDS.find((f: ProviderField) => f.key === key);
      if (!field || !validProviderValue(field, values[key])) {
        return field ? '请检查' + field.name + (field.max ? '（' + (field.min ?? 1) + '–' + field.max + '）' : '') :
          '服务商参数无效';
      }
    }
    if (Number(values['jmax'] ?? 0) < Number(values['jmin'] ?? 0)) {
      return '最大填充不能小于最小填充';
    }
  }
  if (data.extraSecurity['protocol-mode'] === 'inproxy') {
    return '落地代理不能使用 Conduit';
  }
  const active = providerValues(data, direction);
  if ((mode === 'warp_auto' || mode === 'warp_masque') && Number(active['mtu']) > 0 && Number(active['mtu']) < 1280) {
    return 'MASQUE 的 MTU 至少为 1280';
  }
  if (direction === 'unblocker' && mode.startsWith('warp') && mode !== 'warp_masque' &&
    active['endpoint'] === 'custom' && !active['clean-ip']?.trim()) {
    return '请填写自定义服务器';
  }
  return '';
}

export interface ProviderRuntime {
  warp?: Record<string, Object>;
  psiphon?: Record<string, Object>;
  keepServer?: boolean;
}

function providerBlock(values: Record<string, string>, fields: ProviderField[], entry: boolean, mode: string,
  all: boolean = false): Record<string, Object> {
  const result: Record<string, Object> = {};
  for (const field of fields) {
    const key = field.key;
    const value = values[key];
    if (value === undefined || (!all && (!value || !showProviderField(key, entry, mode, values)))) {
      continue;
    }
    if (key === 'ports') {
      result[key] = list(value).map((port: string) => Number(port));
    } else if (key === 'cidrs') {
      result[key] = list(value);
    } else if (field.toggle !== undefined) {
      result[key] = value === 'true';
    } else {
      result[key] = field.max ? Number(value) : value.trim();
    }
  }
  return result;
}

// This projection is the only provider data sent to Go. Never forward the
// other direction's license, inactive pairing IDs or disabled sub-sections.
export function providerRuntime(data: ProviderHops, direction: string, mode: string): ProviderRuntime | undefined {
  const values = providerValues(data, direction);
  const entry = direction === 'unblocker';
  const block = (group: ProviderField[]): Record<string, Object> => providerBlock(values, group, entry, mode);
  const result: ProviderRuntime = {};
  if (data.keepServer) {
    result.keepServer = true;
  }
  if (direction !== 'off' && mode === 'psiphon') {
    result.psiphon = block(PSIPHON_FIELDS);
  } else if (direction !== 'off' && mode.startsWith('warp')) {
    const warp = block(WARP_FIELDS);
    if (!entry || !values['endpoint'] || (values['endpoint'] === 'custom' && mode === 'warp_masque')) {
      warp['endpoint'] = 'profile';
    }
    if (entry) {
      if (values['endpoint'] === 'scan') {
        warp['scanner'] = block(WARP_SCAN);
      }
      if (mode !== 'warp_masque') {
        const noise = block(WARP_NOISE);
        for (const key of Object.keys(noise)) {
          warp[key] = noise[key];
        }
      }
      if (mode === 'warp_masque' || mode === 'warp_auto') {
        warp['masque'] = block(WARP_MASQUE);
      }
      if (mode === 'warp_awg' || mode === 'warp_auto') {
        warp['awg'] = block(WARP_AWG);
      }
    }
    result.warp = warp;
  }
  return Object.keys(result).length ? result : undefined;
}

const BAD_PROVIDER_FILE = '链式代理参数无效';

export function providerJson(data: ProviderHops | undefined, anonymous: boolean): Record<string, Object> {
  const result: Record<string, Object> = {};
  if (!data || anonymous) {
    return result;
  }
  result['psiphon-keep-server'] = data.keepServer;
  for (const direction of ['unblocker', 'extra-security']) {
    const entry = direction === 'unblocker';
    const values = providerValues(data, direction);
    const block = (fields: ProviderField[]): Record<string, Object> => providerBlock(values, fields, entry, '', true);
    const warp = block(entry ? WARP_FIELDS.concat(WARP_NOISE) : WARP_FIELDS.filter((field: ProviderField) =>
      ['license-key', 'mtu'].includes(field.key)));
    const psiphon = block(entry ? PSIPHON_FIELDS : PSIPHON_FIELDS.filter((field: ProviderField) =>
      ['protocol-mode', 'osl-root-url'].includes(field.key)));
    if (values['region'] !== undefined) {
      psiphon['region'] = values['region'] || 'AUTO';
    }
    if (values['tunnel']) {
      warp['tunnel'] = TUNNEL_NAMES[TUNNEL_KEYS.indexOf(values['tunnel'])];
    }
    if (entry) {
      warp['scanner'] = block(WARP_SCAN);
      warp['masque'] = block(WARP_MASQUE);
      warp['awg'] = block(WARP_AWG);
    }
    const hop: Record<string, Object> = { 'warp': warp, 'psiphon': psiphon };
    result[direction] = hop;
  }
  return result;
}

function importProviderField(value: Object, field: ProviderField): string {
  if (field.key === 'ports' || field.key === 'cidrs') {
    if (Array.isArray(value) && value.length <= 64 && value.every((v: Object) =>
      field.key === 'ports' ? typeof v === 'number' : typeof v === 'string')) {
      return (value as Object[]).join(', ');
    }
  } else if (field.toggle !== undefined) {
    if (typeof value === 'boolean') {
      return String(value);
    }
  } else if (field.max !== undefined) {
    if (typeof value === 'number' && Number.isInteger(value)) {
      return String(value);
    }
  } else if (typeof value === 'string' && value.length <= 4096) {
    return value;
  }
  throw new Error(BAD_PROVIDER_FILE);
}

function fileValue(root: Record<string, Object>, path: string): Object | undefined {
  const keys = path.split('.');
  let item: Object = root;
  for (let index = 0; index < keys.length; ++index) {
    if (item === undefined || item === null) {
      return undefined;
    }
    if (typeof item !== 'object' || Array.isArray(item)) {
      throw new Error(BAD_PROVIDER_FILE);
    }
    const record = item as Record<string, Object>;
    for (let end = keys.length; end > index; --end) {
      const child = record[keys.slice(index, end).join('.')];
      if (child !== undefined) {
        item = child;
        index = end - 1;
        break;
      }
      if (end === index + 1) {
        return undefined;
      }
    }
  }
  return item;
}

// A settings transfer changes preferences only. It cannot grant service terms,
// activate a chain, choose an upstream profile or accept a pairing on its own.
export function providerFromJson(json: Record<string, Object>, base?: ProviderHops): ProviderHops | undefined {
  const result = copyProviderHops(base);
  let changed = false;
  if (json['psiphon-keep-server'] !== undefined) {
    if (typeof json['psiphon-keep-server'] !== 'boolean') {
      throw new Error(BAD_PROVIDER_FILE);
    }
    result.keepServer = json['psiphon-keep-server'] as boolean;
    changed = true;
  }
  for (const direction of ['unblocker', 'extra-security']) {
    const entry = direction === 'unblocker';
    const values = providerValues(result, direction);
    const read = (name: string, fields: ProviderField[]): void => {
      const prefix = direction + '.' + name;
      for (const field of fields) {
        const value = fileValue(json, prefix + '.' + field.key);
        if (value !== undefined && value !== null) {
          // A fresh Android export carries empty credentials in both directions.
          // Only a nonempty replacement may overwrite a locally stored secret.
          if (field.secret && typeof value === 'string' && !value.trim() && values[field.key]) {
            continue;
          }
          values[field.key] = importProviderField(value, field);
          changed = true;
        }
      }
    };
    read('warp', WARP_FIELDS.filter((f: ProviderField) => entry || ['license-key', 'mtu'].includes(f.key)));
    read('psiphon', PSIPHON_FIELDS.filter((f: ProviderField) => entry || ['protocol-mode', 'osl-root-url'].includes(f.key)));
    if (entry) {
      read('warp', WARP_NOISE);
      read('warp.scanner', WARP_SCAN);
      read('warp.masque', WARP_MASQUE);
      read('warp.awg', WARP_AWG);
    }
    const region = fileValue(json, direction + '.psiphon.region');
    if (region !== undefined) {
      if (typeof region !== 'string') {
        throw new Error(BAD_PROVIDER_FILE);
      }
      values['region'] = region === 'AUTO' ? '' : (REGION_KEYS[ANDROID_REGIONS.indexOf(region)] ?? region);
      changed = true;
    }
    const mode = fileValue(json, direction + '.mode');
    const tunnel = fileValue(json, direction + '.warp.tunnel') ??
      (typeof mode === 'string' && mode.startsWith('warp') ? mode : undefined);
    if (tunnel !== undefined) {
      if (typeof tunnel !== 'string') {
        throw new Error(BAD_PROVIDER_FILE);
      }
      values['tunnel'] = TUNNEL_KEYS[TUNNEL_NAMES.indexOf(tunnel)] ?? tunnel;
      changed = true;
    }
  }
  const issue = providerIssue(result, 'off', 'profile');
  if (issue) {
    throw new Error(issue);
  }
  return changed || base ? result : undefined;
}
