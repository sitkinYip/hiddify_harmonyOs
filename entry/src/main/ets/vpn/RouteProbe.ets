export interface RouteProbe {
  destination: string;
  inbound: string;
  addresses: string[];
  dnsFailure: string;
  dnsRules: string[];
  servers: string[];
  rule: string;
  chain: string[];
  rejection: string;
  hijack: boolean;
}

export interface RouteProbeReply {
  code: number;
  route?: RouteProbe;
}

// A URL's path, query and fragment never belong in the search IPC, in
// diagnostics or in the result heading. Leave the port to hcore's parser.
export function routeTarget(input: string): string {
  const text = input.trim();
  if (!text || text.length > 4096 || /[\u0000-\u001f\u007f]/.test(text)) {
    return '';
  }
  const match = text.match(/^([a-z][a-z0-9+.-]*:\/\/)?([^\/?#]+)/i);
  if (!match || (!match[1] && match[0] !== text) || /[\s@\\]/.test(match[2]) || match[0].length > 384) {
    return '';
  }
  return match[0];
}

export function searchFilter(input: string): string {
  if (input.includes('://')) {
    return routeTarget(input).replace(/^[a-z][a-z0-9+.-]*:\/\//i, '');
  }
  return input;
}

export function routeProcess(name: string): boolean {
  return !name || (name.length <= 128 && /^[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z0-9_]+)+$/.test(name));
}

// The OS applies the VPN allowlist or blocklist before the core sees a
// packet. A probe for an excluded app must not do DNS via the VPN.
export function bypassesVpn(name: string, mode: string, apps: string[], self: string): boolean {
  if (!name || name === self) {
    return false;
  }
  return (mode === 'include' && !apps.includes(name)) || (mode === 'exclude' && apps.includes(name));
}

function shortList(list: string[], limit: number): boolean {
  return Array.isArray(list) && list.length <= limit &&
    list.every((part: string): boolean => typeof part === 'string' && part.length <= 1024);
}

export function validRoute(report: RouteProbe): boolean {
  return !!report && typeof report.hijack === 'boolean' &&
    [report.destination, report.inbound, report.dnsFailure, report.rule, report.rejection]
      .every((field: string) => typeof field === 'string' && field.length <= 1024) &&
    shortList(report.addresses, 128) && shortList(report.dnsRules, 32) &&
    shortList(report.servers, 16) && shortList(report.chain, 16) &&
    (!!report.rejection || report.hijack || report.chain.length > 0);
}

export function routeFailure(reason: string, dns: boolean = false): string {
  switch (reason) {
    case 'nxdomain': return '域名不存在或已被拦截';
    case 'empty': return '未返回地址';
    case 'drop': return '规则丢弃数据包';
    case 'reject': return '规则拒绝连接';
    case 'timeout': return dns ? '解析超时' : '试算超时';
    case 'network': return '出站不支持该传输协议';
    case 'outbound': return '未找到可用出站';
    default: return dns ? '解析失败' : '无法确定出站';
  }
}

export function routeIssue(code: number): string {
  switch (code) {
    case 19: return '请连接 VPN 后再试';
    case 20: return '请输入域名、IP 或网址，端口范围为 1–65535';
    case 22: return '连接已变化，请重新试算';
    case 23: return '正在试算，请稍后重试';
    case 24: return '试算超时，请重试';
    default: return '试算失败，请重试';
  }
}
