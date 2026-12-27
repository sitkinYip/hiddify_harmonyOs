import { AppSettings, effectiveSettings, RuleSet, regionLabel } from '../settings/SettingsStore';

export interface CheckAddress {
  source?: string;
  ip: string;
  country: string;
  asn: number;
  org: string;
  region: string;
  city: string;
  zone: string;
  network: string;
  registered: string;
  port?: number;
}

export interface NetworkTarget {
  name: string;
  status: number;
  time: number;
  reason: string;
}

export interface NetResult {
  id: number;
  status: number;
  targets: NetworkTarget[];
}

export interface CheckReport {
  done: boolean;
  error: boolean;
  progress: number;
  results?: NetResult[];
  suggestion: number;
  v4?: CheckAddress;
  v6?: CheckAddress;
  fallback?: CheckAddress;
  preferred: string;
  alternate: string;
  dns?: CheckAddress[];
  seen?: CheckAddress[];
  configured?: CheckAddress;
  rtc?: CheckAddress[];
  peers?: CheckAddress[];
}

export interface CheckReply {
  code: number;
  direct?: string;
  check?: CheckReport;
}

export interface CheckRow {
  label: string;
  text: string;
  note: string;
}

export interface CheckCard {
  id: string;
  name: string;
  status: string;
  rows: CheckRow[];
  level: number;
}

export const LEVELS: string[] = ['未发现泄漏', '无法判断', '需要核对', '发现泄漏'];
const NETWORK_LABELS: string[] = ['HTTP 连通性', '系统 DNS', '公共 DNS · UDP', 'TLS', 'QUIC', 'IPv6'];
const NETWORK_RESULTS: string[] = ['检测中', '通过', '部分通过', '失败'];
export const SUGGESTIONS: string[] = ['检测中', '网络通畅', '部分 TLS 站点可达', 'UDP 可用', '只有 DNS 可用',
  '网络可能需要登录', '未检测到网络连接', '仅 HTTP 可用'];
export const SUGGESTION_NOTES: string[] = ['', '所有 TLS 测试均通过。', '可尝试其他 TLS 节点。',
  '可以尝试支持 QUIC 的节点。', '请检查网络限制，或更换网络。', '请在系统中完成网络认证，再重新检测。',
  '检查移动数据或 Wi-Fi 后重试。', '未建立安全连接，请检查网络设置。'];

export function networkCards(report: CheckReport): CheckCard[] {
  return (report.results ?? []).map((item: NetResult): CheckCard => {
    const rows = item.targets.map((target: NetworkTarget): CheckRow => {
      const note = target.reason === 'wrong' ? '响应异常' : (target.reason === 'timeout' ? '超时' :
        NETWORK_RESULTS[target.status]);
      return { label: target.name, text: note, note: target.status === 0 ? '' : target.time + ' ms' };
    });
    return { id: 'net-' + item.id, name: NETWORK_LABELS[item.id], status: NETWORK_RESULTS[item.status],
      level: item.status === 0 ? 1 : (item.status === 1 ? 0 : item.status), rows: rows };
  });
}

export function sameNetwork(a: CheckAddress, b?: CheckAddress): boolean {
  return !!b && !!a.ip && (a.ip === b.ip || (a.asn > 0 && a.asn === b.asn));
}

interface Classification {
  name: string;
  level: number;
}

export function classify(a: CheckAddress, real: CheckAddress | undefined, exits: CheckAddress[],
  region: string, dns: boolean = false, chosen?: CheckAddress): Classification {
  if (sameNetwork(a, real)) {
    return { name: a.ip === real?.ip ? '直连地址' : '直连网络', level: 3 };
  }
  if (dns && sameNetwork(a, chosen)) {
    return { name: '指定的 DNS', level: 0 };
  }
  if (exits.some((e: CheckAddress) => sameNetwork(a, e))) {
    return { name: '代理网络', level: 0 };
  }
  if (dns && [13335, 15169, 19281, 42, 36692].includes(a.asn)) {
    return { name: '公共 DNS', level: 0 };
  }
  const inExit = !!a.country && exits.some((e: CheckAddress) => a.country === e.country);
  // A phone region is only a hint, never proof that two networks coincide.
  if (!inExit && a.country && (a.country === real?.country || a.country === region)) {
    return { name: '与本地地区相同', level: 2 };
  }
  if (dns && inExit) {
    return { name: '与出口地区相同', level: 0 };
  }
  return { name: '其他网络', level: 2 };
}

export function directRoutes(config: AppSettings): string[] {
  const active = effectiveSettings(config);
  const routes: string[] = [];
  if (active.final === 'direct') {
    routes.push('默认直连');
  }
  if (active.cnDirect && active.routeRegion !== 'other') {
    routes.push(active.routeRegion && active.routeRegion !== 'cn' ? regionLabel(active.routeRegion) + '直连' : '国内直连');
  }
  if (active.systemDirect) {
    routes.push('系统服务直连');
  }
  if (active.appMode !== 'all' && active.apps.length) {
    routes.push(active.appMode === 'include' ? '仅代理指定应用' : '指定应用绕过 VPN');
  }
  active.rules.forEach((rule, index: number) => {
    if (rule.enabled && (rule.outbound === 'direct' || rule.outbound === 'direct_with_fragment')) {
      routes.push(rule.name || '直连规则 ' + (index + 1));
    }
  });
  active.ruleSets?.forEach((rule: RuleSet, index: number) => {
    if (rule.enabled && rule.outbound === 'direct') {
      routes.push(rule.name || '直连规则集 ' + (index + 1));
    }
  });
  return routes;
}

function addressRow(label: string, a: CheckAddress): CheckRow {
  const details: string[] = [];
  for (const part of [a.country, a.region, a.city, a.asn > 0 ? 'AS' + a.asn : '', a.org,
    a.zone, a.network, a.registered && a.registered !== a.country ? '注册地 ' + a.registered : '']) {
    if (part && !details.includes(part)) {
      details.push(part);
    }
  }
  return { label: label, text: a.ip + (a.port ? ' · ' + a.port : ''), note: details.join(' · ') };
}

function item(id: string, title: string, rows: CheckRow[], level: number, status: string = ''): CheckCard {
  return { id: id, name: title, rows: rows, level: level, status: status || LEVELS[level] };
}

export function leakCards(report: CheckReport, real: CheckAddress | undefined, config: AppSettings,
  region: string, peers: CheckAddress[] = [], baselineStatus: string = '未取得对照地址',
  real6?: CheckAddress): CheckCard[] {
  const cards: CheckCard[] = [];
  const exits: CheckAddress[] = [];
  const ips: CheckRow[] = [];
  const baseline = (a: CheckAddress): CheckAddress | undefined => a.ip.includes(':') ? real6 : real;
  const compare = (a: CheckAddress): CheckAddress | undefined => {
    const other = a.ip.includes(':') ? real : real6;
    return sameNetwork(a, other) ? other : baseline(a);
  };
  let risk = real || real6 ? 0 : 1;
  for (const addr of [real, real6]) {
    if (addr) {
      const label = addr.ip.includes(':') ? '直连 IPv6' : '直连 IPv4';
      ips.push(addressRow(addr.source ? label + ' · ' + addr.source : label, addr));
    }
  }
  if (!real && !real6 && !report.v4 && !report.v6 && !report.fallback) {
    ips.push({ label: '直连', text: baselineStatus, note: '' });
  }
  for (const a of [report.v4, report.v6, report.fallback]) {
    if (!a) {
      continue;
    }
    const label = a === report.v4 ? 'IPv4' : (a === report.v6 ? 'IPv6' : '出口');
    const match = sameNetwork(a, compare(a));
    if (match) {
      risk = 3;
    } else if (!baseline(a)) {
      risk = Math.max(risk, 1);
      ips.push({ label: a.ip.includes(':') ? '直连 IPv6' : '直连 IPv4', text: baselineStatus, note: '' });
    } else if (a === report.v6) {
      risk = Math.max(risk, classify(a, compare(a), exits, region).level);
    }
    ips.push(addressRow(label + (match ? ' · 直连网络' : '') + (a.source ? ' · ' + a.source : ''), a));
    exits.push(a);
  }
  for (const a of report.seen ?? []) {
    if (sameNetwork(a, compare(a))) {
      risk = 3;
    } else if (!baseline(a)) {
      risk = Math.max(risk, 1);
    }
    if (!exits.some((e: CheckAddress) => e.ip === a.ip)) {
      ips.push(addressRow('DNS 检测所见', a));
      exits.push(a);
    }
  }
  if (report.preferred) {
    ips.push({ label: '优先协议', text: report.preferred, note: report.alternate ? '回退到 ' + report.alternate : '' });
  }
  if (!report.v4 || !report.v6) {
    ips.push({ label: '未收到响应', text: !report.v4 && !report.v6 ? 'IPv4、IPv6' :
      (report.v4 ? 'IPv6' : 'IPv4'), note: '' });
  }
  if (!report.v4 && !report.v6) {
    risk = Math.max(risk, 1);
  }
  cards.push(item('exit', '公网地址', ips, risk));
  const dns: CheckRow[] = [];
  let dnsLevel = !report.dns?.length || !exits.length ? 1 : 0;
  if (report.configured) {
    const answered = report.dns?.some((a: CheckAddress) => sameNetwork(a, report.configured));
    dns.push(addressRow(answered ? '已匹配设置' : '设置的 DNS', report.configured));
    if (report.dns?.length && !answered) {
      dnsLevel = 2;
      dns.push({ label: '设置的 DNS 未匹配', text: '可能使用了备用解析器', note: '' });
    }
  }
  for (const a of report.dns ?? []) {
    const kind = classify(a, compare(a), exits, region, true, report.configured);
    dns.push(addressRow(kind.name, a));
    dnsLevel = Math.max(dnsLevel, kind.level);
  }
  cards.push(item('dns', 'DNS', dns, dnsLevel, !report.dns?.length ? '未检测到解析器' : ''));
  const rtc: CheckRow[] = [];
  let rtcLevel = !report.rtc?.length || !exits.length ? 1 : 0;
  for (const a of report.rtc ?? []) {
    const kind = classify(a, compare(a), exits, region);
    if (!baseline(a)) {
      rtcLevel = Math.max(rtcLevel, 1);
    }
    rtc.push(addressRow((a.ip.includes(':') ? 'IPv6 · ' : 'IPv4 · ') + kind.name, a));
    rtcLevel = Math.max(rtcLevel, kind.level);
  }
  cards.push(item('rtc', 'WebRTC', rtc, rtcLevel, !rtc.length ? '未收到 STUN 回包' : ''));
  const direct = directRoutes(config);
  cards.push(item('route', '分流设置', direct.map((name: string): CheckRow => {
    return { label: name, text: '直连', note: '' };
  }), direct.length ? 2 : 0, direct.length ? '有直连例外' : '无公网直连规则'));
  if (peers.length) {
    const peerRows: CheckRow[] = [];
    let level = 0;
    for (const a of peers) {
      const kind = classify(a, compare(a), exits, region);
      if (!baseline(a)) {
        level = Math.max(level, 1);
      }
      level = Math.max(level, kind.level);
      peerRows.push(addressRow(kind.name, a));
    }
    cards.push(item('torrent', 'BT 客户端', peerRows, level));
  }
  return cards;
}

export function overallLevel(cards: CheckCard[]): number {
  return cards.reduce((worst: number, card: CheckCard) => Math.max(worst, card.level), 0);
}
