export function warningLabel(reason: string): string {
  switch (reason) {
    case 'plaintext': return '明文传输';
    case 'no_cipher': return '未加密';
    case 'weak_cipher': return '加密算法较弱';
    case 'tls_insecure': return '已跳过 TLS 证书校验';
    default: return reason ? '安全性较低' : '';
  }
}

export interface NodeAddress {
  ip: string;
  country: string;
  region: string;
  city: string;
  org: string;
  asn: string;
  kinds?: string[];
  risk?: number;
}

export interface ServiceResult {
  id: string;
  category: number;
  status: number;
  region: string;
  detail: string;
  reason?: string;
}

export interface NodeInfo {
  index: number;
  protocol: string;
  port: number;
  server: NodeAddress;
  exit: NodeAddress;
  warning: string;
  reason?: string;
  upgrade: string;
  removeAt: number;
  failure: string;
  hop: string;
  hopType: string;
  deepSearch?: boolean;
  hopDelay: number;
  running: boolean;
  services: ServiceResult[];
}

export interface InfoReply {
  code: number;
  meta?: NodeInfo;
}

export interface FlagInfo {
  index: number;
  server: string;
  exit: string;
}

export const SITE_IDS: string[] = ['chatgpt', 'claude', 'gemini', 'grok', 'copilot', 'antigravity', 'notebooklm',
  'qwen', 'meta_ai', 'netflix', 'youtube_premium', 'youtube_music', 'spotify', 'prime_video', 'tiktok', 'discord',
  'google_search', 'wikipedia_editing', 'steam', 'playstation', 'ip_type'];
const SERVICES: string[] = ['ChatGPT', 'Claude', 'Gemini', 'Grok', 'Copilot', 'Antigravity', 'NotebookLM',
  '通义千问', 'Meta AI', 'Netflix', 'YouTube Premium', 'YouTube Music', 'Spotify', 'Prime Video', 'TikTok',
  'Discord', 'Google 搜索', '维基百科编辑', 'Steam', 'PlayStation', 'IP 类型'];
const RESULTS: string[] = ['检测中', '可用', '部分可用', '受限', '未知', '检测失败'];

export function serviceName(id: string): string {
  return SERVICES[SITE_IDS.indexOf(id)] ?? '未知服务';
}

export function serviceResult(item: ServiceResult): string {
  return (RESULTS[item.status] ?? '未知') + (item.region ? ' · ' + item.region : '');
}

function kindName(key: string): string {
  switch (key) {
    case 'datacenter': return '数据中心';
    case 'vpn': return 'VPN';
    case 'proxy': return '代理';
    case 'tor': return 'Tor';
    case 'mobile': return '移动网络';
    case 'residential': return '住宅网络';
    default: return '';
  }
}

export function addressKinds(value: NodeAddress): string {
  return (value.kinds ?? []).map(kindName).filter((name: string): boolean => !!name).join('、');
}

export function serviceReason(item: ServiceResult): string {
  switch (item.reason) {
    case 'originals': return '仅可播放自制内容';
    case 'challenge': return '需要人机验证';
    case 'editing': return '当前地址无法编辑';
    case 'no_plan': return '页面未提供订阅方案';
    case 'by_address': return '按出口地区判断';
    case 'region': return '此地区暂不提供服务';
    case 'refused': return '服务拒绝当前地址';
    case 'licensed': return '授权内容未返回结果';
    default: return '';
  }
}

export function infoError(code: number): string {
  switch (code) {
    case 14: return '节点已变化，请重新打开详情';
    case 19: return '连接 VPN 后再检测';
    case 23: return '已有检测正在进行';
    case 24: return '未及时收到核心响应';
    case 27: return '该节点已用作链式代理，无法单独检测';
    case 29: return '该链路无法单独检测';
    default: return '未能获取节点信息，请重试';
  }
}

export function issueLabel(code: string): string {
  switch (code) {
    case 'network': return '连接失败，请检查网络或更换节点';
    case 'timeout': return '连接超时';
    case 'tls': return 'TLS 验证失败，请检查证书和服务器名称';
    case 'dns': return '无法解析服务器地址';
    case 'dependent': return '该节点依赖其他出站';
    case 'lookup': return '未能查到 IP 信息';
    default: return '';
  }
}

export function flagFor(entries: FlagInfo[], index: number): FlagInfo {
  return entries.find((item: FlagInfo): boolean => item.index === index) ??
    { index: index, server: '', exit: '' };
}

export function rememberFlag(entries: FlagInfo[], value: NodeInfo, count: number): FlagInfo[] {
  if (!Number.isInteger(value.index) || value.index < 0 || value.index >= count) {
    return entries;
  }
  if (!(value.server.country || value.exit.country)) {
    // Drop a previous result when a re-check failed or was cancelled.
    return entries.some((item: FlagInfo) => item.index === value.index) ?
      entries.filter((item: FlagInfo) => item.index !== value.index) : entries;
  }
  const flags: FlagInfo = { index: value.index, server: value.server.country, exit: value.exit.country };
  return [flags].concat(entries.filter((item: FlagInfo): boolean => item.index !== flags.index).slice(0, 63));
}

export function eligibleDelays(delays: number[], sleeping?: number[], excluded?: number[]): number[] {
  if (!sleeping?.length && !excluded?.length) {
    return delays;
  }
  const resting = new Set<number>((sleeping ?? []).concat(excluded ?? []));
  return delays.map((value: number, index: number): number => resting.has(index) ? -1 : value);
}

export function failedPool(delays: number[], count: number, testing: boolean): boolean {
  return count > 0 && !testing && delays.length === count && delays.every((ms: number) => ms === -1);
}

// Cached measurements fill zeroes in the list. Neither those values nor
// a parked/excluded member are evidence of a current connection failure.
export function failedChecks(delays: number[] | undefined, count: number, testing: boolean,
  sleeping?: number[], excluded?: number[]): boolean {
  if (!delays || testing || count < 1 || delays.length !== count) {
    return false;
  }
  if (!sleeping?.length && !excluded?.length) {
    return failedPool(delays, count, testing);
  }
  const omit = new Set<number>((sleeping ?? []).concat(excluded ?? []));
  let tested = false;
  for (let i = 0; i < count; i++) {
    if (!omit.has(i)) {
      if (delays[i] !== -1) {
        return false;
      }
      tested = true;
    }
  }
  return tested;
}

export function activeMember(selected: string, names: string[], auto: string, active: number,
  distributed: boolean, recent: number): number {
  const index = selected === auto ? (distributed ? recent : active) : names.indexOf(selected);
  return Number.isInteger(index) && index >= 0 && index < names.length ? index : -1;
}

export function statusDelay(ms: number, live: boolean = false): string {
  if (ms > 0) {
    return ms + ' ms';
  }
  if (ms === -2) {
    return '测速中';
  }
  if (ms === -1) {
    return '无响应';
  }
  return live ? '测延迟' : '未测速';
}
