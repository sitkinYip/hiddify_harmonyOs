import { url, util } from '@kit.ArkTS';
import core from 'libhiddify.so';
import { AppSettings, BUILTIN_FILES, BUILTIN_ROUTES, RouteRule, RuleSet, copyRule, copySettings, newRule, removeStaleChoices,
  routingKeys, validTarget, validateRule, SUFFIX_REGIONS } from './SettingsStore';
import { editableRule, routeItems, RouteItem, RULE_ACTIONS, ruleMatches, setRouteEnabled } from './RouteModel';

// v6.2.1 uses Dart protobuf's writeToJson, i.e. field numbers, not the
// proto3 JSON mapping. The clipboard wraps that JSON string once more.
const PREFIX = 'hiddify:///settings/routing-options?';
const LIMIT = 4 * 1024 * 1024;
const GEO = 'https://raw.githubusercontent.com/hiddify/hiddify-geo/rule-set/';
const EXTRA = 'https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/';
const URLS = [GEO + 'country/geosite-cn.srs', GEO + 'country/geoip-cn.srs', EXTRA + 'geosite-cn.srs',
  GEO + 'block/geosite-category-ads-all.srs', EXTRA + 'geosite-category-ads-all.srs',
  GEO + 'block/geosite-malware.srs', GEO + 'block/geosite-phishing.srs', GEO + 'block/geosite-cryptominers.srs',
  GEO + 'block/geoip-malware.srs', GEO + 'block/geoip-phishing.srs', EXTRA + 'geosite-huawei.srs',
  GEO + 'country/geosite-ir.srs', GEO + 'country/geoip-ir.srs', GEO + 'country/geosite-ru.srs',
  GEO + 'country/geoip-ru.srs', GEO + 'country/geoip-af.srs', GEO + 'country/geoip-id.srs',
  GEO + 'country/geoip-tr.srs', GEO + 'country/geoip-br.srs'];
const NETWORK = ['all', 'tcp', 'udp'];
const PROTOCOL = ['tls', 'http', 'quic', 'stun', 'dns', 'bittorrent'];
const INVALID = '路由规则格式有误';
// The protobuf JSON names of repeated fields are singular. Also accept
// proto field names and Dart property names, without silently dropping an
// unfamiliar condition (e.g. converting a narrow direct rule to all TCP).
const FIELDS: string[][] = [
  [], ['1', 'list_order', 'listOrder'], ['2', 'enabled'], ['3', 'name'], ['4', 'outbound'],
  ['5', 'rule_set', 'rule_sets', 'ruleSets'], ['6', 'package_name', 'package_names', 'packageNames'],
  ['7', 'process_name', 'process_names', 'processNames'], ['8', 'process_path', 'process_paths', 'processPaths'],
  ['9', 'network'], ['10', 'port_range', 'port_ranges', 'portRanges'],
  ['11', 'source_port_range', 'source_port_ranges', 'sourcePortRanges'], ['12', 'protocol', 'protocols'],
  ['13', 'ip_cidr', 'ip_cidrs', 'ipCidrs'], ['14', 'source_ip_cidr', 'source_ip_cidrs', 'sourceIpCidrs'],
  ['15', 'domain', 'domains'], ['16', 'domain_suffix', 'domain_suffixes', 'domainSuffixes'],
  ['17', 'domain_keyword', 'domain_keywords', 'domainKeywords'],
  ['18', 'domain_regex', 'domain_regexes', 'domainRegexes'], ['19', 'proxy_filter', 'proxyFilter']
];

export interface ImportPlan {
  items: RouteItem[];
  downloads: string[];
}

export function isBuiltinName(name: string): boolean {
  return BUILTIN_ROUTES.includes(name) || name === 'builtin:appleDirect';
}

// Show the parsed host, including nonstandard ports. Tokens can be present
// even on a URL with no path, and must not become a visible rule-set name.
export function ruleHost(address: string): string {
  try {
    const parsed = url.URL.parseURL(address);
    return parsed.hostname + (parsed.port ? ':' + parsed.port : '');
  } catch {
    return '无效地址';
  }
}

function reference(config: AppSettings, file: string): string {
  const index = BUILTIN_FILES.indexOf(file);
  if (index >= 0) {
    return URLS[index];
  }
  const set = config.ruleSets?.find(r => r.file === file);
  if (!set) {
    throw new Error('请先修复缺失的规则集引用');
  }
  return set.url || 'local:' + file;
}

function encodeItem(config: AppSettings, item: RouteItem, index: number): Record<string, Object> {
  const rule = editableRule(item);
  if (!item.key.startsWith('builtin:') && isBuiltinName(rule.name)) {
    throw new Error('规则名称与安卓版内置规则重复，请重命名后再导出');
  }
  const row: Record<string, Object> = {};
  row['1'] = index;
  row['2'] = rule.enabled;
  row['3'] = item.key.startsWith('builtin:') ? item.key : rule.name;
  row['4'] = RULE_ACTIONS.indexOf(rule.outbound);
  row['5'] = (rule.ruleSets ?? []).map(file => reference(config, file));
  if (rule.packageNames?.length) {
    row['6'] = rule.packageNames.slice();
  }
  row['9'] = NETWORK.indexOf(rule.network);
  row['10'] = rule.ports;
  row['11'] = rule.sourcePorts ?? [];
  row['12'] = (rule.protocols ?? []).map((name: string): number => {
    const value = PROTOCOL.indexOf(name);
    if (value < 0) {
      throw new Error('安卓版路由格式不支持协议 ' + name);
    }
    return value;
  });
  row['13'] = rule.ipCidrs;
  row['14'] = rule.sourceIPCidrs ?? [];
  row['15'] = rule.domains;
  row['16'] = rule.domainSuffixes;
  row['17'] = rule.domainKeywords;
  row['18'] = rule.domainRegexes ?? [];
  row['19'] = rule.proxyFilter ?? '';
  return row;
}

export function exportRoutes(config: AppSettings, link: boolean): string {
  const result: Record<string, Object> = {};
  result['1'] = routeItems(config).map((item: RouteItem, index: number) => encodeItem(config, item, index));
  const json = JSON.stringify(result);
  const encoder = util.TextEncoder.create('utf-8');
  if (encoder.encodeInto(json).byteLength > LIMIT) {
    throw new Error('导出内容超过 4 MB，请减少规则数量');
  }
  if (!link) {
    return json;
  }
  // Uri.queryParameters on Android turns an unescaped "+" into a space.
  const encoded = new util.Base64Helper().encodeToStringSync(encoder.encodeInto(JSON.stringify(json)));
  const uri = PREFIX + 'routeRule=' + encoded.replace(/\+/g, '%2B');
  if (uri.length > 65536) {
    throw new Error('链接过长，请改用保存文件');
  }
  return uri;
}

function decodeLink(input: string): string {
  const parts = input.slice(PREFIX.length).split('#')[0].split('&').filter(pair => pair.startsWith('routeRule='));
  if (parts.length !== 1) {
    throw new Error(INVALID);
  }
  const encoded = decodeURIComponent(parts[0].slice('routeRule='.length)).replace(/ /g, '+');
  if (encoded.length % 4 !== 0 || !/^[a-zA-Z0-9+/]+={0,2}$/.test(encoded)) {
    throw new Error(INVALID);
  }
  return util.TextDecoder.create('utf-8').decodeToString(new util.Base64Helper().decodeSync(encoded));
}

function decodeRows(source: string): Record<string, Object>[] {
  let input = source.trim();
  try {
    if (input.length > LIMIT) {
      throw new Error(INVALID);
    }
    if (input.slice(0, PREFIX.length).toLowerCase() === PREFIX) {
      input = decodeLink(input);
    }
    if (input.startsWith('"')) {
      input = JSON.parse(input) as string;
    }
    const data = JSON.parse(input) as Record<string, Object>;
    if (typeof data !== 'object' || Array.isArray(data) || Object.keys(data).length !== 1) {
      throw new Error(INVALID);
    }
    const rows = data['1'] ?? data['rules'];
    if (!Array.isArray(rows) || rows.length === 0 || rows.length > 148) {
      throw new Error(INVALID);
    }
    return rows as Record<string, Object>[];
  } catch {
    throw new Error(INVALID);
  }
}

function normalizeFields(raw: Record<string, Object>): Record<string, Object> {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    throw new Error(INVALID);
  }
  const row: Record<string, Object> = {};
  for (const key of Object.keys(raw)) {
    const index = FIELDS.findIndex(names => names.includes(key)).toString();
    if (index === '-1' || row[index] !== undefined || raw[key] === null) {
      throw new Error(INVALID);
    }
    row[index] = raw[key];
  }
  return row;
}

function strings(row: Record<string, Object>, index: number): string[] {
  const value = row[index.toString()] ?? [];
  if (!Array.isArray(value) || value.length > 256 || value.some((v: Object): boolean => typeof v !== 'string')) {
    throw new Error(INVALID);
  }
  return value as string[];
}

function enumName(value: Object, values: string[]): string {
  if (typeof value === 'string' && values.includes(value)) {
    return value;
  }
  if (typeof value === 'number' && Number.isInteger(value) && values[value]) {
    return values[value];
  }
  throw new Error(INVALID);
}

function resolve(value: string, config: AppSettings, needed: Set<string>): string {
  const index = URLS.indexOf(value);
  if (index >= 0) {
    return BUILTIN_FILES[index];
  }
  const set = config.ruleSets?.find(r => value === r.url || value === 'local:' + r.file);
  if (set) {
    return set.file;
  }
  if (value.startsWith('local:')) {
    throw new Error('未找到引用的本地规则集，请在原设备导入');
  }
  if (!validTarget(value)) {
    throw new Error('规则集仅支持 HTTPS 地址');
  }
  needed.add(value);
  return value;
}

function decodeItem(raw: Record<string, Object>, config: AppSettings, needed: Set<string>): RouteItem {
  const row = normalizeFields(raw);
  const label = row['3'];
  const enabled = row['2'] ?? false;
  if (typeof label !== 'string' || /[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]/.test(label) ||
    typeof enabled !== 'boolean') {
    throw new Error(INVALID);
  }
  const packages = strings(row, 6);
  if (strings(row, 7).length || strings(row, 8).length) {
    throw new Error('不支持按进程名称或路径匹配');
  }
  if (isBuiltinName(label)) {
    if (packages.length) {
      throw new Error('内置规则不支持来源应用条件');
    }
    return { key: label === 'builtin:appleDirect' ? 'builtin:systemDirect' : label,
      name: label, enabled: label !== 'builtin:appleDirect' && enabled };
  }
  const rule = newRule();
  rule.name = label;
  // A portable package name is not authorization to use a local UID.
  // Keep the complete condition for explicit review in the editor.
  rule.enabled = enabled && packages.length === 0;
  if (packages.length) {
    rule.packageNames = packages;
  }
  rule.outbound = enumName(row['4'] ?? 0, RULE_ACTIONS);
  rule.network = enumName(row['9'] ?? 0, NETWORK);
  const region = config.routeRegion ?? 'cn';
  const suffixes = strings(row, 16);
  const files: string[] = [];
  for (const ref of strings(row, 5)) {
    if (ref.includes('{region}') && region === 'other') {
      throw new Error('此规则需要指定直连地区');
    }
    const address = ref.replace(/\{region\}/g, region);
    const code = SUFFIX_REGIONS.find(code => address === GEO + 'country/geosite-' + code + '.srs');
    if (code) {
      if (!suffixes.includes(code)) {
        suffixes.push(code);
      }
    } else {
      files.push(resolve(address, config, needed));
    }
  }
  rule.ruleSets = files;
  rule.ports = strings(row, 10);
  rule.sourcePorts = strings(row, 11);
  const protocols = row['12'] ?? [];
  if (!Array.isArray(protocols) || protocols.length > PROTOCOL.length) {
    throw new Error(INVALID);
  }
  rule.protocols = (protocols as Object[]).map(value => enumName(value, PROTOCOL));
  rule.ipCidrs = strings(row, 13);
  rule.sourceIPCidrs = strings(row, 14);
  rule.domains = strings(row, 15);
  rule.domainSuffixes = suffixes;
  rule.domainKeywords = strings(row, 17);
  rule.domainRegexes = strings(row, 18);
  const filter = row['19'] ?? '';
  if (typeof filter !== 'string') {
    throw new Error(INVALID);
  }
  rule.proxyFilter = rule.outbound === 'proxy' || packages.length ? filter.trim() : '';
  const problem = validateRule(rule);
  if (problem) {
    throw new Error(problem);
  }
  return { key: 'rule:' + rule.id, name: label, enabled: rule.enabled, rule: rule };
}

// Prepare a preview without making network requests or changing settings.
export async function previewRoutes(config: AppSettings, source: string): Promise<ImportPlan> {
  const needed = new Set<string>();
  const items: RouteItem[] = [];
  const seen = new Set<string>();
  for (const row of decodeRows(source)) {
    const item = decodeItem(row, config, needed);
    if (!seen.has(item.key)) {
      items.push(item);
      seen.add(item.key);
    }
  }
  if ((config.ruleSets?.length ?? 0) + needed.size > 16) {
    throw new Error('规则集总数超过 16 个');
  }
  const filters = new Set<string>();
  const patterns = new Set<string>();
  for (const item of items) {
    if (item.rule?.proxyFilter) {
      filters.add(item.rule.proxyFilter);
    }
    item.rule?.domainRegexes?.forEach((pattern: string): void => {
      patterns.add(pattern);
    });
  }
  for (const filter of Array.from(filters)) {
    await ruleMatches(filter, []);
  }
  // The native rule-set parser accepts 256 regexes per validation call.
  // Individual custom rules have this limit, not a whole exported list.
  const expressions = Array.from(patterns);
  for (let i = 0; i < expressions.length; i += 256) {
    const payload = '{"version":1,"rules":[{"domain_regex":' + JSON.stringify(expressions.slice(i, i + 256)) + '}]}';
    const bytes = util.TextEncoder.create('utf-8').encodeInto(payload);
    if (await core.validateRules(bytes.buffer, false) !== 1) {
      throw new Error('域名正则表达式无效');
    }
  }
  return { items: items, downloads: Array.from(needed) };
}

function standalone(rule: RouteRule, sets: RuleSet[], order: string[]): RuleSet | undefined {
  if (rule.ruleSets?.length !== 1 || rule.network !== 'all' || rule.proxyFilter || rule.outbound === 'direct_with_fragment' ||
    rule.domains.length || rule.domainSuffixes.length || rule.domainKeywords.length || rule.ipCidrs.length ||
    rule.ports.length || rule.sourcePorts?.length || rule.sourceIPCidrs?.length || rule.domainRegexes?.length ||
    rule.protocols?.length || rule.packageNames?.length) {
    return undefined;
  }
  return sets.find(set => set.file === rule.ruleSets?.[0] && !order.includes('set:' + set.file));
}

export function applyRoutes(config: AppSettings, plan: ImportPlan, staged: RuleSet[], append: boolean): AppSettings {
  const next = copySettings(config);
  const oldOrder = routingKeys(config);
  const order: string[] = [];
  const missing = BUILTIN_ROUTES.slice();
  next.ruleSets = (next.ruleSets ?? []).concat(staged);
  if (!append) {
    next.rules = [];
    next.ruleSets.forEach((set: RuleSet): void => {
      set.enabled = false;
    });
  }
  for (const item of plan.items) {
    if (!item.rule) {
      if (!append && missing.includes(item.key)) {
        missing.splice(missing.indexOf(item.key), 1);
        order.push(item.key);
        setRouteEnabled(next, item.key, item.enabled);
      }
      continue;
    }
    const rule = copyRule(item.rule);
    if (rule.packageNames?.length) {
      rule.enabled = false;
    }
    rule.ruleSets = rule.ruleSets?.map((file: string): string => staged.find(s => s.url === file)?.file ?? file);
    const set = append ? undefined : standalone(rule, next.ruleSets, order);
    if (set) {
      set.name = rule.name;
      set.outbound = rule.outbound;
      set.enabled = rule.enabled;
      order.push('set:' + set.file);
    } else {
      next.rules.push(rule);
      order.push(item.key);
    }
  }
  if (append) {
    next.ruleOrder = order.concat(oldOrder);
  } else {
    missing.forEach((key: string): void => setRouteEnabled(next, key,
      key === 'builtin:bypassLan' || key === 'builtin:bypassRegion'));
    next.ruleOrder = missing.concat(order);
  }
  removeStaleChoices(next);
  return next;
}
