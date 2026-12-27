import core from 'libhiddify.so';
import { AppSettings, RuleChoice, RouteRule, RuleSet, routingKeys, newRule,
  SYSTEM_SUFFIXES, BUILTIN_ROUTES, copySettings, libraryFiles, regionLabel, SUFFIX_REGIONS } from './SettingsStore';

export const GROUP_MODES: string[] = ['all', 'contains', 'exact', 'regex'];
export const FILE_LABELS: string[] = ['中国域名', '中国 IP', '中国域名补充', '广告域名', '广告域名补充',
  '恶意软件域名', '钓鱼域名', '挖矿域名', '恶意软件 IP', '钓鱼 IP', '华为服务域名',
  '伊朗域名', '伊朗 IP', '俄罗斯域名', '俄罗斯 IP', '阿富汗 IP', '印度尼西亚 IP', '土耳其 IP', '巴西 IP'];
export const BUILTIN_LABELS: string[] = ['绕过局域网', '系统服务直连', '拦截广告', '国内直连'];
export const LAN_RANGES: string[] = ['10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16', '127.0.0.0/8',
  '169.254.0.0/16', '224.0.0.0/4', '0.0.0.0/32', 'fc00::/7', 'fe80::/10', '::1/128', 'ff00::/8', '::/128'];
export const RULE_ACTIONS: string[] = ['proxy', 'direct', 'direct_with_fragment', 'block'];
export const RULE_ACTION_NAMES: string[] = ['代理', '直连', '分片直连', '拦截'];
export const SOURCE_ACTIONS: string[] = ['proxy', 'block'];
export const SOURCE_ACTION_NAMES: string[] = ['代理', '拦截'];

export interface SourceApp {
  bundleName: string;
  label: string;
  available: boolean;
}

// Only verified bindings are selectable. A stale or imported package remains
// visible until explicitly removed, never silently widening the rule.
export function sourceRows(available: SourceApp[], chosen: string[], query: string): SourceApp[] {
  const selected = new Set<string>(chosen);
  const live = new Set<string>(available.map((item: SourceApp): string => item.bundleName));
  const missing: SourceApp[] = [];
  for (const name of chosen) {
    if (!live.has(name)) {
      missing.push({ bundleName: name, label: '', available: false });
    }
  }
  const needle = query.trim().toLowerCase();
  const rows = missing.concat(available).filter((item: SourceApp): boolean =>
    !needle || item.bundleName.toLowerCase().includes(needle) || item.label.toLowerCase().includes(needle));
  return rows.sort((a: SourceApp, b: SourceApp): number =>
    Number(selected.has(b.bundleName)) - Number(selected.has(a.bundleName)));
}

export interface RouteItem {
  region?: string;
  key: string;
  name: string;
  enabled: boolean;
  rule?: RouteRule;
  set?: RuleSet;
}

export function routeItems(config: AppSettings): RouteItem[] {
  return routingKeys(config).map((key: string): RouteItem => {
    const model: RouteItem = { key: key, name: '', enabled: false };
    if (key.startsWith('rule:')) {
      model.rule = config.rules.find(r => 'rule:' + r.id === key);
    } else if (key.startsWith('set:')) {
      model.set = config.ruleSets?.find(r => 'set:' + r.file === key);
    }
    if (model.rule) {
      model.name = model.rule.name;
      model.enabled = model.rule.enabled;
    } else if (model.set) {
      model.name = model.set.name ?? '';
      model.enabled = model.set.enabled;
    } else {
      switch (key) {
        case 'builtin:bypassLan': model.name = BUILTIN_LABELS[0]; model.enabled = config.bypassLan; break;
        case 'builtin:systemDirect': model.name = BUILTIN_LABELS[1]; model.enabled = !!config.systemDirect; break;
        case 'builtin:blockAds': model.name = BUILTIN_LABELS[2]; model.enabled = !!config.blockAds; break;
        case 'builtin:bypassRegion':
          model.region = config.routeRegion ?? 'cn';
          model.name = model.region === 'cn' ? BUILTIN_LABELS[3] : regionLabel(model.region) + '直连';
          model.enabled = !!config.cnDirect;
          break;
      }
    }
    return model;
  });
}

export function setRouteEnabled(config: AppSettings, key: string, enabled: boolean): void {
  switch (key) {
    case 'builtin:bypassLan': config.bypassLan = enabled; break;
    case 'builtin:systemDirect': config.systemDirect = enabled; break;
    case 'builtin:blockAds': config.blockAds = enabled; break;
    case 'builtin:bypassRegion':
      config.cnDirect = enabled;
      if (enabled) {
        config.splitDns = true;
      }
      break;
    default:
      const rule = config.rules.find(r => 'rule:' + r.id === key);
      const set = config.ruleSets?.find(r => 'set:' + r.file === key);
      if (rule && !(enabled && rule.packageNames?.length)) {
        rule.enabled = enabled;
      } else if (set) {
        set.enabled = enabled;
      }
  }
}

export function editableRule(item: RouteItem): RouteRule {
  if (item.rule) {
    return item.rule;
  }
  const rule = newRule();
  rule.name = item.name;
  rule.enabled = item.enabled;
  rule.outbound = item.set?.outbound ?? 'direct';
  if (item.set) {
    rule.ruleSets = [item.set.file];
  } else if (item.key === 'builtin:blockAds') {
    rule.outbound = 'block';
    rule.ruleSets = libraryFiles('ads');
  } else if (item.key === 'builtin:bypassRegion') {
    const region = item.region ?? 'cn';
    rule.ruleSets = libraryFiles(region);
    if (SUFFIX_REGIONS.includes(region)) {
      rule.domainSuffixes = [region];
    }
  } else if (item.key === 'builtin:bypassLan') {
    rule.ipCidrs = LAN_RANGES.slice();
  } else if (item.key === 'builtin:systemDirect') {
    rule.domainSuffixes = SYSTEM_SUFFIXES.slice();
    rule.ruleSets = libraryFiles('system');
  }
  return rule;
}

export function resetRoutes(config: AppSettings): AppSettings {
  const next = copySettings(config);
  next.rules = [];
  next.ruleOrder = BUILTIN_ROUTES.slice();
  next.ruleChoices = [];
  next.bypassLan = true;
  next.systemDirect = false;
  next.blockAds = false;
  next.cnDirect = true;
  next.splitDns = true;
  next.ruleSets?.forEach((set: RuleSet): void => {
    set.enabled = false;
  });
  return next;
}

// RE2 escaping matches Android's ProxyFilter, including a literal trailing $.
const META: string = '\\.+*?()|[]{}^$';

export function proxyExpression(mode: string, text: string): string {
  const value = text.trim();
  if (!value || mode === 'all') {
    return '';
  }
  if (mode === 'regex') {
    return value;
  }
  const escaped = value.split('').map((c: string): string => META.includes(c) ? '\\' + c : c).join('');
  return mode === 'exact' ? '^' + escaped + '$' : escaped;
}

export interface FilterEntry {
  mode: string;
  text: string;
}

export function parseProxyExpression(pattern: string): FilterEntry {
  pattern = pattern.trim();
  if (!pattern) {
    return { mode: 'all', text: '' };
  }
  const exact = pattern.startsWith('^') && pattern.endsWith('$') && pattern.length > 2;
  const inner = exact ? pattern.slice(1, -1) : pattern;
  const plain = inner.replace(/\\([\\.+*?()|[\]{}^$])/g, '$1');
  const mode = exact ? 'exact' : 'contains';
  if (proxyExpression(mode, plain) === pattern) {
    return { mode: mode, text: plain };
  }
  return { mode: 'regex', text: pattern };
}

interface PreviewReply {
  code: number;
  members?: number[];
}

export async function ruleMatches(filter: string, names: string[]): Promise<number[]> {
  const response: Promise<string> = core.command(JSON.stringify({ op: 'ruleMatches', query: filter, sites: names }));
  const reply = JSON.parse(await response) as PreviewReply;
  if (reply.code !== 0) {
    throw new Error('请检查节点正则表达式，使用 Go RE2 语法');
  }
  return reply.members ?? [];
}

export function routeFilters(config: AppSettings): string[] {
  const all = new Set<string>();
  config.rules.forEach((rule: RouteRule): void => {
    if (rule.proxyFilter && rule.outbound === 'proxy') {
      all.add(rule.proxyFilter);
    }
  });
  return Array.from(all);
}

export function selectRuleChoice(config: AppSettings, choice: RuleChoice): void {
  const current = (config.ruleChoices ?? []).filter((c: RuleChoice): boolean =>
    c.filter !== choice.filter || c.profile !== choice.profile);
  if (choice.mode !== 'default') {
    current.push(choice);
  }
  config.ruleChoices = current.slice(-512);
}
