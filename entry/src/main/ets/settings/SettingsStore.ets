import { common } from '@kit.AbilityKit';
import { util, url } from '@kit.ArkTS';
import { preferences, relationalStore } from '@kit.ArkData';
import { fileIo } from '@kit.CoreFileKit';
import { ProviderHops, copyProviderHops, providerIssue } from './ProviderOptions';
import { NODE_REGIONS } from '../components/NodeRegion';

export interface RouteRule {
  id: string;
  name: string;
  enabled: boolean;
  outbound: string;
  network: string;
  domains: string[];
  domainSuffixes: string[];
  domainKeywords: string[];
  ipCidrs: string[];
  ports: string[];
  domainRegexes?: string[];
  sourceIPCidrs?: string[];
  sourcePorts?: string[];
  protocols?: string[];
  packageNames?: string[];
  ruleSets?: string[];
  proxyFilter?: string;
}

export interface RuleChoice {
  filter: string;
  mode: string;
  node: string;
  profile: string;
}

export interface RuleSet {
  file: string;
  enabled: boolean;
  outbound: string;
  name?: string;
  url?: string;
  updatedAt?: number;
}

// Kept outside AppSettings. The VPN extension, Go core and settings exports
// must never receive the installation's subscription identifier.
export interface SubscriptionIdentity {
  enabled: boolean;
  perHost: boolean;
  seed: string;
}

export function defaultIdentity(): SubscriptionIdentity {
  return { enabled: false, perHost: true, seed: '' };
}

export function validIdentity(value: SubscriptionIdentity): boolean {
  return !!value && typeof value.enabled === 'boolean' && typeof value.perHost === 'boolean' &&
    typeof value.seed === 'string' && ((!value.enabled && !value.seed) || /^[\x21-\x7e]{1,256}$/.test(value.seed));
}

export interface AppSelection {
  selected: string[];
  deselected: string[];
}

// Only the current projection (appMode + apps) is needed by the tunnel.
// Keep the two manual lists and region matches in the encrypted settings row.
export interface AppLists {
  include: AppSelection;
  exclude: AppSelection;
  mode: string;
  region: string;
  source: string;
  recommended: string[];
  updatedAt: number;
}

export const APP_REGIONS: string[] = ['cn', 'ir', 'ru', 'af', 'id', 'tr', 'br', 'other'];

export interface AppSettings {
  serviceMode?: string;
  mixedPort?: number;
  enableMixedPort?: boolean;
  localProxyInVpn?: boolean;
  localProxyAuth?: boolean;
  allowConnectionFromLan?: boolean;
  lanSharingPort?: number;
  lanSharingAllowedIps?: string[];
  // undefined has never been activated. An empty string is an explicit removal.
  lanSharingPassword?: string;
  hideLocalProxyOnPick?: boolean;
  bestIndex?: number;
  userAgent?: string;
  haptics?: boolean;
  killSwitch?: boolean;
  killSwitchAllowLan?: boolean;
  killSwitchCustomRouting?: boolean;
  killSwitchHold?: boolean;
  killSwitchInQuickSettings?: boolean;
  autoMode?: string;
  autoRegions?: string[];
  preferSameRegion?: boolean;
  balancerStrategy?: string;
  intervalCustom?: boolean;
  transferCheck?: boolean;
  uploadBytes?: number;
  downloadBytes?: number;
  chainStatus?: string;
  chainMode?: string;
  chainConsent?: string;
  psiphonRegion?: string;
  providerHops?: ProviderHops;
  chainProfileId?: string;
  chainGroup?: boolean;
  chainNode?: string;
  tlsFragment?: boolean;
  tlsFragmentPackets?: string;
  tlsFragmentSize?: string;
  tlsFragmentSleep?: string;
  tlsMixedSniCase?: boolean;
  tlsPadding?: boolean;
  tlsPaddingSize?: string;
  theme: string;
  memoryLimit?: boolean;
  notify: boolean;
  noticeSpeed?: boolean;
  noticeNames?: boolean;
  appMode: string;
  apps: string[];
  appLists?: AppLists;
  mtu: number;
  strictRoute?: boolean;
  tunExcludeRanges?: string[];
  tunImplementation?: string;
  certificateStore?: string;
  ipv6: boolean;
  ipv6Mode?: string;
  resolveDestination?: boolean;
  bypassLan: boolean;
  final: string;
  rules: RouteRule[];
  ruleOrder?: string[];
  ruleChoices?: RuleChoice[];
  systemDirect?: boolean;
  dns: string;
  directDns?: string;
  regionalDns?: boolean;
  dnsFallback?: boolean;
  splitDns?: boolean;
  fakeDns?: boolean;
  dnsStrategy?: string;
  directDnsStrategy?: string;
  cnDirect?: boolean;
  routeRegion?: string;
  blockAds?: boolean;
  blockQuic?: boolean;
  ruleSets?: RuleSet[];
  ruleUpdateHours?: number;
  testUrl: string;
  timeoutMs: number;
  intervalSec: number;
  toleranceMs: number;
  concurrency: number;
  quickItems: string[];
}

export const QUICK_ITEMS: string[] = ['mode', 'share', 'extra', 'unblocker', 'ipv6', 'apps', 'lan', 'final', 'dns', 'rules'];
export const RULE_UPDATE_INTERVALS: number[] = [0, 24, 120, 168, 720];
export const AUTO_MODES: string[] = [
  'lowest', 'stable', 'spread', 'first-alive', 'gaming', 'streaming', 'speed', 'first'
];
export const BALANCER_STRATEGIES: string[] = [
  '', 'pool', 'round-robin', 'consistent-hashing', 'sticky-sessions', 'lowest-delay'
];
export const MODE_LABELS: Record<string, string> = {
  'lowest': '最低延迟', 'stable': '保持稳定', 'spread': '负载均衡', 'first-alive': '首个可用',
  'gaming': '游戏', 'streaming': '流媒体', 'speed': '最高带宽', 'first': '固定首个'
};
export const BALANCER_LABELS: Record<string, string> = {
  '': '自动节点池', 'pool': '固定节点池', 'round-robin': '轮询',
  'consistent-hashing': '一致性哈希', 'sticky-sessions': '会话保持', 'lowest-delay': '最低延迟'
};
export const TRANSFER_SIZES: number[] = [0, 1024, 2048, 4096, 8192, 16384, 32768, 65536, 131072];
export const TLS_PACKETS: string[] = ['tlshello', '1-1', '1-2', '1-3', '1-4', '1-5'];
export const WARP_MODES: string[] = ['warp_auto', 'warp', 'warp_awg', 'warp_masque'];
const OUTBOUNDS: string[] = ['proxy', 'direct', 'block'];

// Ordered as in v6.2.1. "Other" suppresses the regional route, not the
// user's choice of custom rules referencing a particular country's library.
export const ROUTE_REGIONS: string[] = ['ir', 'cn', 'ru', 'af', 'id', 'tr', 'br', 'other'];
export const ROUTE_NAMES: string[] = ['伊朗', '中国', '俄罗斯', '阿富汗', '印度尼西亚', '土耳其', '巴西', '其他'];
export const LIBRARY_GROUPS: string[] = ['cn', 'ads', 'system', 'ir', 'ru', 'af', 'id', 'tr', 'br'];
// The upstream workflow copies Iran's list for AF and BR and the Russian
// government list for ID and TR. Match the correct country suffix and IPs,
// never silently direct unrelated domains. See docs/advanced-routing.md.
export const SUFFIX_REGIONS: string[] = ['af', 'id', 'tr', 'br'];

export function libraryFiles(group: string): string[] {
  switch (group) {
    case 'cn': return ['geosite-cn.srs', 'geoip-cn.srs', 'geosite-cn-extra.srs'];
    case 'ads': return ['geosite-ads.srs', 'geosite-ads-extra.srs', 'geosite-malware.srs',
      'geosite-phishing.srs', 'geosite-cryptominers.srs', 'geoip-malware.srs', 'geoip-phishing.srs'];
    case 'system': return ['geosite-huawei.srs'];
    case 'ir':
    case 'ru': return ['geosite-' + group + '.srs', 'geoip-' + group + '.srs'];
    default: return SUFFIX_REGIONS.includes(group) ? ['geoip-' + group + '.srs'] : [];
  }
}

export const BUILTIN_FILES: string[] = LIBRARY_GROUPS.reduce((files: string[], group: string): string[] =>
  files.concat(libraryFiles(group)), new Array<string>());

export function libraryEnabled(group: string, config: AppSettings): boolean {
  if (group === 'ads') {
    return !!config.blockAds;
  }
  if (group === 'system') {
    return !!config.systemDirect;
  }
  return !!config.cnDirect && group !== 'other' && group === (config.routeRegion ?? 'cn');
}

export function libraryUsed(group: string, config: AppSettings): boolean {
  const names = libraryFiles(group);
  return libraryEnabled(group, config) ||
    !!config.rules?.some(rule => rule.enabled && rule.ruleSets?.some(file => names.includes(file)));
}

export function regionLabel(region: string): string {
  return ROUTE_NAMES[ROUTE_REGIONS.indexOf(region)] ?? '中国';
}
export const BUILTIN_ROUTES: string[] = ['builtin:bypassLan', 'builtin:systemDirect', 'builtin:blockAds',
  'builtin:bypassRegion'];
export const SYSTEM_SUFFIXES: string[] = ['hicloud.com', 'dbankcloud.com', 'dbankcdn.com', 'huawei.com',
  'huawei.cn', 'huaweicloud.com'];

// An absent order is the pre-upgrade policy. Existing users must never get a
// different first match just because a new app version adds movable built-ins.
export function routingKeys(config: AppSettings): string[] {
  const keys = config.rules.map((r: RouteRule): string => 'rule:' + r.id)
    .concat((config.ruleSets ?? []).map((s: RuleSet): string => 'set:' + s.file))
    .concat(['builtin:blockAds', 'builtin:bypassRegion', 'builtin:systemDirect', 'builtin:bypassLan']);
  if (config.routeRegion === 'other') {
    keys.splice(keys.indexOf('builtin:bypassRegion'), 1);
  }
  const ordered = (config.ruleOrder ?? []).filter((k: string): boolean => keys.includes(k));
  return ordered.concat(keys.filter((k: string): boolean => !ordered.includes(k)));
}

export function removeStaleChoices(config: AppSettings): void {
  config.ruleChoices = config.ruleChoices?.filter((choice: RuleChoice): boolean => config.rules.some(
    (r: RouteRule): boolean => r.outbound === 'proxy' && r.proxyFilter === choice.filter));
}

export function referenceRevision(config: AppSettings, prior: string, next: string): void {
  config.rules.forEach((r: RouteRule): void => {
    r.ruleSets = r.ruleSets?.map((file: string): string => file === prior ? next : file);
  });
  config.ruleOrder = config.ruleOrder?.map((key: string): string => key === 'set:' + prior ? 'set:' + next : key);
}

// v6.2.1 renamed balance to spread. Keep legacy first separate from the
// failover mode so a fixed choice cannot silently switch to another proxy.
export function normalizeAutoMode(mode?: string): string {
  return mode === 'balance' ? 'spread' : (mode === undefined ? 'lowest' : mode);
}

export function autoModeLabel(config: AppSettings): string {
  const mode = normalizeAutoMode(config.autoMode);
  const strategy = config.balancerStrategy;
  if (mode === 'spread' && strategy && BALANCER_STRATEGIES.includes(strategy)) {
    return BALANCER_LABELS[strategy];
  }
  return AUTO_MODES.includes(mode) ? MODE_LABELS[mode] : MODE_LABELS['lowest'];
}

export function defaultCheckInterval(mode?: string): number {
  return mode === 'gaming' ? 60 : 600;
}

// Older versions persisted only the effective interval. A non-default value
// is always a user choice. New saves also remember explicit default values.
export function hasCustomInterval(config: AppSettings): boolean {
  return config.intervalCustom === true || config.intervalSec !== defaultCheckInterval(config.autoMode);
}

export function defaultSettings(): AppSettings {
  return {
    serviceMode: 'tun', mixedPort: 12334, enableMixedPort: true, localProxyInVpn: false, localProxyAuth: false,
    allowConnectionFromLan: false, lanSharingPort: 12338, lanSharingAllowedIps: [], hideLocalProxyOnPick: false,
    theme: 'system', notify: false, noticeSpeed: true, noticeNames: false, userAgent: '', haptics: false, memoryLimit: false,
    killSwitch: false, killSwitchAllowLan: true, killSwitchCustomRouting: false,
    killSwitchHold: true, killSwitchInQuickSettings: false,
    autoMode: 'lowest', balancerStrategy: '', intervalCustom: false,
    autoRegions: [], preferSameRegion: false,
    transferCheck: false, uploadBytes: 0, downloadBytes: 0,
    chainStatus: 'off', chainMode: 'profile', chainConsent: '', psiphonRegion: '',
    chainProfileId: '', chainNode: '',
    tlsFragment: false, tlsFragmentPackets: 'tlshello', tlsFragmentSize: '10-30', tlsFragmentSleep: '2-8',
    tlsMixedSniCase: false, tlsPadding: false, tlsPaddingSize: '1-1500',
    appMode: 'all', apps: [], mtu: 1500, ipv6: false, ipv6Mode: 'ipv4_only', resolveDestination: true, bypassLan: true,
    strictRoute: true, tunExcludeRanges: defaultTunnelRanges(), tunImplementation: 'gvisor', certificateStore: 'chrome',
    final: 'proxy', rules: [], dns: 'tcp://8.8.8.8', directDns: 'alidns', splitDns: true,
    regionalDns: true, dnsFallback: true,
    fakeDns: false, dnsStrategy: 'auto', directDnsStrategy: 'auto',
    cnDirect: true, routeRegion: 'cn', ruleOrder: BUILTIN_ROUTES.slice(),
    systemDirect: false, blockAds: false, blockQuic: true, ruleSets: [], ruleUpdateHours: 120,
    testUrl: 'https://cp.cloudflare.com/generate_204',
    timeoutMs: 5000, intervalSec: 600, toleranceMs: 30, concurrency: 4,
    // Keep 'lan' for the existing bypass preference. Android's LAN row is sharing.
    quickItems: ['mode', 'share', 'extra', 'unblocker']
  };
}

export function newRule(): RouteRule {
  return {
    id: util.generateRandomUUID(), name: '', enabled: true, outbound: 'proxy', network: 'all',
    domains: [], domainSuffixes: [], domainKeywords: [], ipCidrs: [], ports: [],
    domainRegexes: [], sourceIPCidrs: [], sourcePorts: [], protocols: []
  };
}

export function copyRule(rule: RouteRule): RouteRule {
  const result: RouteRule = {
    id: rule.id, name: rule.name, enabled: rule.enabled, outbound: rule.outbound, network: rule.network,
    domains: rule.domains.slice(), domainSuffixes: rule.domainSuffixes.slice(),
    domainKeywords: rule.domainKeywords.slice(), ipCidrs: rule.ipCidrs.slice(), ports: rule.ports.slice(),
    domainRegexes: rule.domainRegexes?.slice(), sourceIPCidrs: rule.sourceIPCidrs?.slice(),
    sourcePorts: rule.sourcePorts?.slice(), protocols: rule.protocols?.slice()
  };
  if (rule.ruleSets) {
    result.ruleSets = rule.ruleSets.slice();
  }
  if (rule.packageNames !== undefined) {
    result.packageNames = rule.packageNames.slice();
  }
  if (rule.proxyFilter !== undefined) {
    result.proxyFilter = rule.proxyFilter;
  }
  return result;
}

export function copySettings(config: AppSettings): AppSettings {
  const sets = (config.ruleSets ?? []).map((r: RuleSet): RuleSet => {
    return { enabled: r.enabled, outbound: r.outbound, file: r.file, name: r.name, url: r.url, updatedAt: r.updatedAt };
  });
  const result: AppSettings = {
    serviceMode: config.serviceMode ?? 'tun', mixedPort: config.mixedPort ?? 12334,
    enableMixedPort: config.enableMixedPort ?? true, localProxyInVpn: config.localProxyInVpn ?? false,
    localProxyAuth: config.localProxyAuth ?? false, allowConnectionFromLan: config.allowConnectionFromLan ?? false,
    lanSharingPort: config.lanSharingPort ?? 12338, lanSharingAllowedIps: config.lanSharingAllowedIps?.slice() ?? [],
    hideLocalProxyOnPick: config.hideLocalProxyOnPick ?? false,
    userAgent: config.userAgent, haptics: config.haptics,
    killSwitch: config.killSwitch ?? false, killSwitchAllowLan: config.killSwitchAllowLan ?? true,
    killSwitchCustomRouting: config.killSwitchCustomRouting ?? false, killSwitchHold: config.killSwitchHold ?? true,
    killSwitchInQuickSettings: config.killSwitchInQuickSettings ?? false,
    autoMode: normalizeAutoMode(config.autoMode), balancerStrategy: config.balancerStrategy ?? '',
    autoRegions: config.autoRegions?.slice() ?? [], preferSameRegion: config.preferSameRegion ?? false,
    intervalCustom: hasCustomInterval(config), transferCheck: config.transferCheck, uploadBytes: config.uploadBytes,
    downloadBytes: config.downloadBytes, chainStatus: config.chainStatus, chainMode: config.chainMode,
    chainConsent: config.chainConsent, psiphonRegion: config.psiphonRegion, chainProfileId: config.chainProfileId,
    chainNode: config.chainNode, tlsFragment: config.tlsFragment, tlsFragmentPackets: config.tlsFragmentPackets,
    tlsFragmentSize: config.tlsFragmentSize, tlsFragmentSleep: config.tlsFragmentSleep,
    tlsMixedSniCase: config.tlsMixedSniCase, tlsPadding: config.tlsPadding, tlsPaddingSize: config.tlsPaddingSize,
    theme: config.theme, notify: config.notify, noticeSpeed: config.noticeSpeed !== false,
    noticeNames: config.noticeNames === true, appMode: config.appMode, apps: config.apps?.slice() ?? [],
    memoryLimit: config.memoryLimit ?? false,
    mtu: config.mtu, ipv6: config.ipv6, bypassLan: config.bypassLan, final: config.final,
    strictRoute: config.strictRoute ?? true, tunExcludeRanges: config.tunExcludeRanges?.slice() ?? defaultTunnelRanges(),
    tunImplementation: config.tunImplementation ?? 'gvisor', certificateStore: config.certificateStore ?? 'system',
    rules: (config.rules ?? []).map(copyRule), ruleSets: sets, dns: config.dns, directDns: config.directDns,
    fakeDns: config.fakeDns ?? false, dnsStrategy: normalizeDnsStrategy(config.dnsStrategy),
    directDnsStrategy: normalizeDnsStrategy(config.directDnsStrategy),
    ruleUpdateHours: config.ruleUpdateHours ?? 120,
    routeRegion: config.routeRegion,
    splitDns: config.splitDns, cnDirect: config.cnDirect, blockAds: config.blockAds, testUrl: config.testUrl,
    timeoutMs: config.timeoutMs, intervalSec: config.intervalSec, toleranceMs: config.toleranceMs,
    concurrency: config.concurrency, quickItems: config.quickItems?.slice() ?? []
  };
  if (config.bestIndex !== undefined) {
    result.bestIndex = config.bestIndex;
  }
  if (config.lanSharingPassword !== undefined) {
    result.lanSharingPassword = config.lanSharingPassword;
  }
  if (config.chainGroup !== undefined) {
    result.chainGroup = config.chainGroup;
  }
  if (config.providerHops !== undefined) {
    result.providerHops = copyProviderHops(config.providerHops);
  }
  if (config.systemDirect !== undefined) {
    result.systemDirect = config.systemDirect;
  }
  if (config.blockQuic !== undefined) {
    result.blockQuic = config.blockQuic;
  }
  // Missing fields belong to the previous dual-stack/single-resolver format.
  // Do not enroll existing installations in fallback DNS on an unrelated save.
  if (config.ipv6Mode !== undefined) {
    result.ipv6Mode = routeFamily(config);
  }
  if (config.resolveDestination !== undefined) {
    result.resolveDestination = config.resolveDestination;
  }
  if (config.regionalDns !== undefined) {
    result.regionalDns = config.regionalDns;
  }
  if (config.dnsFallback !== undefined) {
    result.dnsFallback = config.dnsFallback;
  }
  if (config.ruleOrder) {
    result.ruleOrder = config.ruleOrder.slice();
  }
  if (config.ruleChoices) {
    result.ruleChoices = config.ruleChoices.map((choice: RuleChoice): RuleChoice => {
      return { filter: choice.filter, mode: choice.mode, node: choice.node, profile: choice.profile };
    });
  }
  if (config.appLists) {
    result.appLists = copyAppLists(config.appLists);
  }
  return result;
}

// v6.2.1 withKillSwitch suppresses the built-in region bypass only. Explicit
// user routes still apply. The LAN exception belongs to the blocking tunnel,
// not to the connected session's bypassLan rule. Never persist this projection.
export function effectiveSettings(config: AppSettings): AppSettings {
  const active = copySettings(config);
  if (!active.allowConnectionFromLan) {
    active.lanSharingAllowedIps = [];
    if (!active.localProxyAuth && active.lanSharingPassword !== undefined) {
      active.lanSharingPassword = undefined;
    }
  }
  if (active.appLists) {
    active.appLists = undefined;
  }
  if (active.killSwitch) {
    active.strictRoute = true;
    active.tunExcludeRanges = active.tunExcludeRanges?.filter((item: string): boolean => item.startsWith('!'));
  }
  if (active.killSwitch && !active.killSwitchCustomRouting) {
    active.cnDirect = false;
  }
  return active;
}

export function showKillSwitchQuick(config: AppSettings): boolean {
  return config.killSwitch === true || config.killSwitchInQuickSettings === true;
}

// These switches are outside the upstream list of resettable network
// preferences. Never silently release a block through "Reset settings".
export function resetNetworkSettings(config: AppSettings): AppSettings {
  const next = defaultSettings();
  next.killSwitch = config.killSwitch ?? false;
  next.killSwitchAllowLan = config.killSwitchAllowLan ?? true;
  next.killSwitchCustomRouting = config.killSwitchCustomRouting ?? false;
  next.killSwitchHold = config.killSwitchHold ?? true;
  next.killSwitchInQuickSettings = config.killSwitchInQuickSettings ?? false;
  return next;
}

export function splitEntries(text: string): string[] {
  const values = text.trim().split(/[\s,;，；]+/).filter((entry: string): boolean => entry.length > 0);
  return Array.from(new Set<string>(values));
}

function byteCount(text: string): number {
  return text ? util.TextEncoder.create('utf-8').encodeInto(text).byteLength : 0;
}

function bounded(n: number, min: number, max: number): boolean {
  return Number.isSafeInteger(n) && n >= min && n <= max;
}

function decimal(text: string, min: number, max: number): boolean {
  return /^(0|[1-9]\d*)$/.test(text) && bounded(Number(text), min, max);
}

function tlsRange(text: string, min: number, max: number): boolean {
  if (typeof text !== 'string') {
    return false;
  }
  const parts = text.split('-');
  return decimal(parts[0], min, max) &&
    (parts.length === 1 || (parts.length === 2 && decimal(parts[1], Number(parts[0]), max)));
}

// Worst-case payload per cycle. The throughput goal checks six candidates
// plus the incumbent, and always downloads 512 KiB per candidate.
export function transferBudget(config: AppSettings): number {
  return testVolume(config.autoMode ?? 'lowest', config.transferCheck ?? false,
    config.uploadBytes ?? 0, config.downloadBytes ?? 0);
}

// The editor uses this without copying the full routing rule set on every keystroke.
export function testVolume(mode: string, transfer: boolean, uploadBytes: number, downloadBytes: number): number {
  if (mode === 'first') {
    return 0;
  }
  const upload = transfer ? uploadBytes : 0;
  if (mode === 'speed') {
    return 7 * (512 * 1024 + upload);
  }
  return transfer ? 5 * (upload + downloadBytes) : 0;
}

export function needsTransferConsent(previous: AppSettings, next: AppSettings): boolean {
  if (next.autoMode === 'first') {
    return false;
  }
  const bytes = transferBudget(next);
  return (next.transferCheck === true && !previous.transferCheck) ||
    (next.autoMode === 'speed' && previous.autoMode !== 'speed') ||
    bytes > transferBudget(previous) || (bytes > 0 && next.intervalSec < previous.intervalSec);
}

export function chainProvider(mode: string): string {
  return WARP_MODES.includes(mode) ? 'warp' : (mode === 'psiphon' ? 'psiphon' : '');
}

function validateChain(config: AppSettings): string {
  const mode = config.chainMode === undefined ? 'profile' : config.chainMode;
  const provider = chainProvider(mode);
  if ((config.chainStatus !== undefined && !['off', 'unblocker', 'extra_security'].includes(config.chainStatus)) ||
    (mode !== 'profile' && !provider) ||
    (config.chainConsent !== undefined && !['', 'warp', 'psiphon'].includes(config.chainConsent)) ||
    (config.chainProfileId !== undefined && typeof config.chainProfileId !== 'string') ||
    (config.chainGroup !== undefined && typeof config.chainGroup !== 'boolean') ||
    (config.chainGroup && (mode !== 'profile' || !config.chainStatus || config.chainStatus === 'off')) ||
    (config.chainNode !== undefined && typeof config.chainNode !== 'string')) {
    return '链式代理设置无效';
  }
  if (config.providerHops !== undefined) {
    const issue = providerIssue(config.providerHops, config.chainStatus ?? 'off', mode);
    if (issue) {
      return issue;
    }
  }
  if (config.psiphonRegion !== undefined && (typeof config.psiphonRegion !== 'string' ||
    (config.psiphonRegion !== '' && !/^[A-Z]{2}$/.test(config.psiphonRegion)))) {
    return 'Psiphon 地区应为两位大写国家代码';
  }
  if (!config.chainStatus || config.chainStatus === 'off') {
    return mode !== 'profile' || config.chainConsent ? '请关闭第三方代理并清除授权' : '';
  }
  if (provider) {
    if (provider !== config.chainConsent) {
      return '请先阅读并同意所选服务的条款和隐私政策';
    }
    return config.chainProfileId || config.chainNode ? '第三方服务不能同时指定固定节点' : '';
  }
  if (config.chainConsent || !config.chainProfileId?.trim() || !config.chainNode?.trim() ||
    (config.chainNode === '#hdy-auto#' && !config.chainGroup)) {
    return '请为链式代理选择配置文件和固定节点';
  }
  return '';
}

function validateExtras(config: AppSettings): string {
  if ([config.killSwitch, config.killSwitchAllowLan, config.killSwitchCustomRouting,
    config.killSwitchHold, config.killSwitchInQuickSettings].some(
    (value: boolean | undefined): boolean => value !== undefined && typeof value !== 'boolean')) {
    return '请检查断网保护设置';
  }
  if (!AUTO_MODES.includes(normalizeAutoMode(config.autoMode)) ||
    (config.balancerStrategy !== undefined && !BALANCER_STRATEGIES.includes(config.balancerStrategy)) ||
    (config.intervalCustom !== undefined && typeof config.intervalCustom !== 'boolean')) {
    return '请检查自动选择模式、均衡策略和测速间隔';
  }
  if ((config.autoRegions !== undefined && (!uniqueStrings(config.autoRegions, 256) ||
    !config.autoRegions.every((code: string): boolean => NODE_REGIONS.includes(code)))) ||
    (config.preferSameRegion !== undefined && typeof config.preferSameRegion !== 'boolean')) {
    return '请检查自动选择的地区设置';
  }
  if ((config.transferCheck !== undefined && typeof config.transferCheck !== 'boolean') ||
    (config.uploadBytes !== undefined && !TRANSFER_SIZES.includes(config.uploadBytes)) ||
    (config.downloadBytes !== undefined && !TRANSFER_SIZES.includes(config.downloadBytes))) {
    return '请选择测速目标和有效的传输大小';
  }
  const chainError = validateChain(config);
  if (chainError) {
    return chainError;
  }
  if ((config.tlsFragment !== undefined && typeof config.tlsFragment !== 'boolean') ||
    (config.tlsPadding !== undefined && typeof config.tlsPadding !== 'boolean') ||
    (config.tlsFragmentPackets !== undefined && !TLS_PACKETS.includes(config.tlsFragmentPackets)) ||
    (config.tlsMixedSniCase !== undefined && typeof config.tlsMixedSniCase !== 'boolean')) {
    return 'TLS 设置无效';
  }
  if (config.tlsFragmentSize !== undefined && !tlsRange(config.tlsFragmentSize, 1, 1500)) {
    return '分片大小应在 1 至 1500 字节之间，例如 10-30';
  }
  if (config.tlsFragmentSleep !== undefined && !tlsRange(config.tlsFragmentSleep, 0, 500)) {
    return '分片延迟应在 0 至 500 毫秒之间，例如 2-8';
  }
  if (config.tlsPaddingSize !== undefined && !tlsRange(config.tlsPaddingSize, 1, 1500)) {
    return '填充大小应在 1 至 1500 字节之间，例如 1-1500';
  }
  return '';
}

// Keep references in the settings store, never a copy of the subscription.
// Check availability again in the editor and at session creation after a refresh.
export function validateChainSelection(config: AppSettings, activeId: string, selected: string,
  candidates: string[]): string {
  const chainError = validateChain(config);
  if (chainError) {
    return chainError;
  }
  if (!config.chainStatus || config.chainStatus === 'off') {
    return '';
  }
  if (chainProvider(config.chainMode ?? 'profile')) {
    if (!activeId || !selected) {
      return '请先选择主配置文件和节点';
    }
    return '';
  }
  if (config.chainGroup) {
    if (!activeId || config.chainProfileId === activeId) {
      return '请使用另一份配置文件作为节点组';
    }
    return candidates.length && (config.chainNode === '#hdy-auto#' || candidates.includes(config.chainNode ?? '')) ?
      '' : '节点组已失效，请重新选择';
  }
  if (!activeId || !config.chainProfileId || !config.chainNode || !candidates.includes(config.chainNode) ||
    config.chainNode === '#hdy-auto#') {
    return '请选择可用的固定节点';
  }
  if (config.chainProfileId === activeId && (config.chainNode === selected || candidates.length < 2)) {
    return '链式代理需要两个不同的节点';
  }
  return '';
}

export function ipv4(text: string): boolean {
  const parts = text.split('.');
  return parts.length === 4 && parts.every((part: string): boolean => decimal(part, 0, 255));
}

export function ipv6(text: string): boolean {
  // An embedded dotted IPv4 tail occupies two of the eight IPv6 groups.
  if (text.includes('.')) {
    const end = text.lastIndexOf(':') + 1;
    if (!end || !ipv4(text.substring(end))) {
      return false;
    }
    text = text.substring(0, end) + '0:0';
  }
  const sides = text.split('::');
  if (sides.length > 2) {
    return false;
  }
  let groups = 0;
  for (const side of sides) {
    if (!side) {
      continue;
    }
    for (const part of side.split(':')) {
      if (!/^[a-fA-F0-9]{1,4}$/.test(part)) {
        return false;
      }
      groups++;
    }
  }
  return sides.length === 2 ? groups < 8 : groups === 8;
}

function cidr(text: string): boolean {
  const parts = text.split('/');
  const v6 = parts[0].includes(':');
  return (v6 ? ipv6(parts[0]) : ipv4(parts[0])) &&
    (parts.length === 1 || (parts.length === 2 && decimal(parts[1], 0, v6 ? 128 : 32)));
}

export const TRUST_STORES: string[] = ['chrome', 'mozilla', 'system'];
export const TRUST_LABELS: string[] = ['Chrome', 'Mozilla', '系统'];
export const TUN_STACKS: string[] = ['sing15', 'mixed', 'system', 'gvisor'];

export function defaultTunnelRanges(): string[] {
  return ['!100.64.0.0/10', '!fd7a:115c:a1e0::/48'];
}

export function validTunnelRange(range: string): boolean {
  return typeof range === 'string' && range.length <= 48 && cidr(range) && !range.endsWith('/0') &&
    !(range.includes(':') && range.includes('.'));
}

export function tunnelRanges(config: AppSettings): string[] {
  if (config.killSwitch || config.serviceMode === 'proxy') {
    return [];
  }
  return (config.tunExcludeRanges ?? []).filter((entry: string): boolean => !entry.startsWith('!'));
}

function port(text: string): boolean {
  const parts = text.split(':');
  return decimal(parts[0], 1, 65535) &&
    (parts.length === 1 || (parts.length === 2 && decimal(parts[1], Number(parts[0]), 65535)));
}

function domain(text: string): boolean {
  return text.length <= 253 && text.split('.').every((part: string): boolean =>
    /^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$/.test(part));
}

export function validTarget(text: string): boolean {
  if (typeof text !== 'string' || !/^https:\/\/[^/?#@\s\\]+(?:[/?][^\s#\\]*)?$/i.test(text) ||
    /[\x00-\x1f\x7f-\x9f]|%(?![0-9a-f]{2})/i.test(text) || byteCount(text) > 2048) {
    return false;
  }
  try {
    const parsed = url.URL.parseURL(text);
    return parsed.protocol === 'https:' && !!parsed.hostname && !parsed.username && !parsed.password &&
      (!parsed.port || decimal(parsed.port, 1, 65535));
  } catch {
    return false;
  }
}

function uniqueStrings(items: string[], max: number): boolean {
  return Array.isArray(items) && items.length <= max &&
    items.every((item: string): boolean => typeof item === 'string' && item.length > 0) &&
    new Set<string>(items).size === items.length;
}

export function validateRule(rule: RouteRule, self: string = 'com.sitkinyip.hiddify'): string {
  if (!rule || typeof rule.id !== 'string' || !rule.id || typeof rule.name !== 'string' || !rule.name.trim() ||
    rule.name.length > 80 || typeof rule.enabled !== 'boolean') {
    return '请填写规则名称，最多 80 个字符';
  }
  if ((!OUTBOUNDS.includes(rule.outbound) && rule.outbound !== 'direct_with_fragment') ||
    !['all', 'tcp', 'udp'].includes(rule.network)) {
    return '请选择出站方式和网络';
  }
  if (rule.packageNames !== undefined) {
    const issue = validateApps('all', rule.packageNames, self);
    if (issue) {
      return issue;
    }
  }
  const lists: string[][] = [rule.domains, rule.domainSuffixes, rule.domainKeywords, rule.ipCidrs, rule.ports,
    rule.packageNames ?? [],
    rule.domainRegexes ?? [], rule.sourceIPCidrs ?? [], rule.sourcePorts ?? [], rule.protocols ?? [], rule.ruleSets ?? []];
  if (rule.proxyFilter !== undefined && (typeof rule.proxyFilter !== 'string' ||
    byteCount(rule.proxyFilter) > 512 || /[\x00-\x1f]/.test(rule.proxyFilter))) {
    return '节点筛选表达式最多 512 字节，不能含控制字符';
  }
  if (!lists.every((items: string[]): boolean => uniqueStrings(items, 256))) {
    return '每项最多填写 256 个不同的值';
  }
  if (rule.packageNames?.length) {
    if (rule.outbound !== 'proxy' && rule.outbound !== 'block') {
      return '按来源应用匹配仅支持代理或拦截';
    }
    if (rule.outbound === 'block' && rule.proxyFilter?.trim()) {
      return '拦截来源应用时不能指定节点';
    }
    if (rule.protocols?.includes('dns')) {
      return '来源应用条件不适用于 DNS，请移除 dns 协议';
    }
  }
  if (rule.network === 'all' && lists.every((items: string[]): boolean => items.length === 0)) {
    return '请至少设置一个匹配条件';
  }
  if (!rule.domains.every(domain) ||
    !rule.domainSuffixes.every((entry: string): boolean => domain(entry.replace(/^\*?\./, '')))) {
    return '请检查域名和域名后缀，例如 example.com';
  }
  if (!rule.domainKeywords.every((word: string): boolean =>
    byteCount(word) <= 253 && !/[\s\x00-\x1f\x7f-\x9f/:@]/.test(word))) {
    return '域名关键词含无效字符或超过 253 字节';
  }
  const protocols = ['tls', 'http', 'quic', 'dns', 'stun', 'wireguard', 'tailscale-disco', 'bittorrent',
    'dtls', 'ssh', 'rdp', 'ntp'];
  if (rule.protocols?.some((key: string): boolean => !protocols.includes(key))) {
    return '无法识别协议，请用英文小写，例如 tls、http、quic';
  }
  if (rule.domainRegexes?.some((s: string): boolean => byteCount(s) > 512 || /[\x00-\x1f]/.test(s))) {
    return '域名正则每行最多 512 字节，不能含控制字符';
  }
  if (!rule.ipCidrs.every(cidr) || rule.sourceIPCidrs?.some((v: string): boolean => !cidr(v))) {
    return '请检查 IP 或网段，例如 192.168.1.0/24';
  }
  if (!rule.ports.every(port) || rule.sourcePorts?.some((v: string): boolean => !port(v))) {
    return '请填写 1 到 65535 的端口或范围，例如 8000:8090';
  }
  return '';
}

export function copyAppLists(lists: AppLists): AppLists {
  return {
    mode: lists.mode, region: lists.region, source: lists.source,
    recommended: lists.recommended.slice(), updatedAt: lists.updatedAt,
    include: { selected: lists.include.selected.slice(), deselected: lists.include.deselected.slice() },
    exclude: { selected: lists.exclude.selected.slice(), deselected: lists.exclude.deselected.slice() }
  };
}

export function currentApps(lists: AppLists): string[] {
  const list = lists.mode === 'include' ? lists.include : lists.exclude;
  const skipped = new Set<string>(list.deselected);
  const automatic = lists.recommended.filter((id: string): boolean => !skipped.has(id));
  return Array.from(new Set<string>(list.selected.concat(automatic)));
}

export function validAppLists(lists: AppLists, self: string): boolean {
  if (!lists || !['include', 'exclude'].includes(lists.mode) || !APP_REGIONS.includes(lists.region) ||
    !['', 'hiddify', 'local'].includes(lists.source) || !bounded(lists.updatedAt, 0, Number.MAX_SAFE_INTEGER) ||
    (lists.source === 'local' && (lists.mode !== 'exclude' || lists.region !== 'cn')) ||
    (lists.source === 'hiddify' && lists.region === 'other') ||
    validateApps('all', lists.recommended, self) || (!lists.source && lists.recommended.length > 0)) {
    return false;
  }
  for (const list of [lists.include, lists.exclude]) {
    if (!list || validateApps('all', list.selected, self) || validateApps('all', list.deselected, self) ||
      list.selected.some((id: string): boolean => list.deselected.includes(id))) {
      return false;
    }
  }
  return lists.include.selected.length <= 255;
}

export function validateApps(mode: string, apps: string[], self: string): string {
  if (!['all', 'include', 'exclude'].includes(mode)) {
    return '请选择分应用路由模式';
  }
  const limit = mode === 'include' ? 255 : 256;
  if (!uniqueStrings(apps, limit)) {
    return '最多添加 ' + limit + ' 个不同的应用';
  }
  if (mode !== 'all' && apps.length === 0) {
    return '请至少添加一个应用包名';
  }
  if (apps.includes(self)) {
    return '不能添加 Hiddify 本身';
  }
  if (!apps.every((app: string): boolean =>
    app.length <= 128 && /^[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z0-9_]+)+$/.test(app))) {
    return '请检查应用包名，例如 com.example.app';
  }
  return '';
}

export const DNS_KEYS: string[] = ['cloudflare', 'google', 'quad9', 'alidns', 'dnspod'];
export const REMOTE_DNS: string[] = ['local', 'tcp://8.8.8.8', 'tcp://1.1.1.1', 'https://1.1.1.1/dns-query',
  'https://dns.cloudflare.com/dns-query', 'tcp://4.4.2.2'];
export const DIRECT_DNS: string[] = ['local', 'https://223.5.5.5/dns-query', 'udp://223.5.5.5',
  'udp://1.1.1.1', 'udp://1.1.1.2', 'tcp://1.1.1.1', 'https://1.1.1.1/dns-query',
  'https://dns.cloudflare.com/dns-query', '4.4.2.2', '8.8.8.8', '1.1.1.1'];
export const ROUTE_FAMILIES: string[] = ['ipv4_only', 'prefer_ipv4', 'prefer_ipv6'];

export function routeFamily(config: AppSettings): string {
  if (!config.ipv6) {
    return 'ipv4_only';
  }
  return config.ipv6Mode === 'prefer_ipv6' || config.ipv6Mode === 'ipv6_only' ? 'prefer_ipv6' : 'prefer_ipv4';
}

export function setRegionalDns(next: AppSettings, region: string): void {
  if (next.regionalDns) {
    next.directDns = region === 'cn' ? 'alidns' : '1.1.1.1';
  }
}
export const DNS_STRATEGIES: string[] = ['auto', 'prefer_ipv6', 'prefer_ipv4', 'ipv4_only', 'ipv6_only'];

// Hiddify Android v6.2.1 uses the empty string for DomainStrategy.auto.
// Keep saved preferences independent of the VPN's current IPv6 and split DNS switches.
export function normalizeDnsStrategy(value?: string): string {
  return value === undefined || value === '' ? 'auto' : value;
}

export function validDns(value: string): boolean {
  if (typeof value !== 'string' || value.length > 2048 || /[?#@\\\s\x00-\x1f\x7f-\x9f]/.test(value)) {
    return false;
  }
  if (DNS_KEYS.includes(value) || value === 'local' || ipv4(value) || ipv6(value)) {
    return true;
  }
  if (/^https:\/\//i.test(value)) {
    return validTarget(value) && !/^https:\/\/[^/]*:(?:\/|$)/i.test(value) && !/%(?:0.|1.|7f)/i.test(value);
  }
  const parsed = value.match(/^(?:(udp|tcp|tls|quic):\/\/)?(?:\[([0-9a-f:.]+)\]|([a-z0-9.-]+))(?::([0-9]+))?$/i);
  if (!parsed || (parsed[4] && !decimal(parsed[4], 1, 65535))) {
    return false;
  }
  if (parsed[2]) {
    return ipv6(parsed[2]);
  }
  const host = parsed[3];
  return ipv4(host) || (!!parsed[1] && !/^[0-9.]+$/.test(host) && domain(host));
}

function validateRouting(config: AppSettings): string {
  if (config.routeRegion !== undefined && !ROUTE_REGIONS.includes(config.routeRegion)) {
    return '请选择有效的直连地区';
  }
  if (!validDns(config.dns) || (config.directDns !== undefined && !validDns(config.directDns))) {
    return '请输入有效的 IP、UDP、TCP、TLS、QUIC 或 HTTPS 地址';
  }
  if (config.ipv6Mode !== undefined && !ROUTE_FAMILIES.includes(config.ipv6Mode) && config.ipv6Mode !== 'ipv6_only') {
    return '请选择有效的 IPv6 路由模式';
  }
  if ([config.resolveDestination, config.regionalDns, config.dnsFallback].some(
    (v: boolean | undefined): boolean => v !== undefined && typeof v !== 'boolean')) {
    return '请检查 DNS 和路由开关';
  }
  if (!DNS_STRATEGIES.includes(normalizeDnsStrategy(config.dnsStrategy)) ||
    !DNS_STRATEGIES.includes(normalizeDnsStrategy(config.directDnsStrategy))) {
    return '请选择有效的 DNS 解析优先级';
  }
  if ([config.cnDirect, config.blockAds, config.systemDirect, config.splitDns, config.fakeDns, config.blockQuic].some(
    (v: boolean | undefined): boolean => v !== undefined && typeof v !== 'boolean')) {
    return '请检查分流开关';
  }
  if (config.ruleUpdateHours !== undefined && !RULE_UPDATE_INTERVALS.includes(config.ruleUpdateHours)) {
    return '请选择有效的规则库更新周期';
  }
  const sets = config.ruleSets === undefined ? [] : config.ruleSets;
  if (!Array.isArray(sets) || sets.length > 16) {
    return '最多添加 16 个规则集';
  }
  const files = new Set<string>();
  for (const item of sets) {
    if (!item || typeof item.file !== 'string' || !/^custom-[a-zA-Z0-9_-]{1,89}\.(json|srs)$/.test(item.file) ||
      typeof item.name !== 'string' || !item.name.trim() || item.name.length > 80 || files.has(item.file) ||
      typeof item.enabled !== 'boolean' || !OUTBOUNDS.includes(item.outbound) ||
      (item.url !== undefined && !validTarget(item.url)) ||
      (item.updatedAt !== undefined && !bounded(item.updatedAt, 0, Number.MAX_SAFE_INTEGER))) {
      return '请检查规则集名称、来源和出站方式';
    }
    files.add(item.file);
  }
  return '';
}

export function localProxyOpen(config: AppSettings): boolean {
  return config.enableMixedPort !== false && (config.serviceMode === 'proxy' || !!config.localProxyInVpn);
}

export function validateListeners(config: AppSettings): string {
  if ((config.serviceMode !== undefined && !['tun', 'proxy'].includes(config.serviceMode)) ||
    (config.enableMixedPort !== undefined && typeof config.enableMixedPort !== 'boolean') ||
    (config.allowConnectionFromLan !== undefined && typeof config.allowConnectionFromLan !== 'boolean') ||
    (config.localProxyInVpn !== undefined && typeof config.localProxyInVpn !== 'boolean') ||
    (config.localProxyAuth !== undefined && typeof config.localProxyAuth !== 'boolean') ||
    (config.hideLocalProxyOnPick !== undefined && typeof config.hideLocalProxyOnPick !== 'boolean')) {
    return '代理设置格式不正确';
  }
  if (config.serviceMode === 'proxy' && config.killSwitch) {
    return '断网保护需要 VPN 模式';
  }
  if ((config.mixedPort !== undefined && !bounded(config.mixedPort, 1, 65535)) ||
    (config.lanSharingPort !== undefined && !bounded(config.lanSharingPort, 1, 65535))) {
    return '端口应为 1 至 65535 之间的整数';
  }
  if ((config.mixedPort ?? 12334) === (config.lanSharingPort ?? 12338)) {
    return '本机端口和共享端口不能相同';
  }
  if (config.lanSharingAllowedIps !== undefined && (!Array.isArray(config.lanSharingAllowedIps) ||
    config.lanSharingAllowedIps.length > 256 ||
    config.lanSharingAllowedIps.some((ip: string): boolean => typeof ip !== 'string' || !cidr(ip)))) {
    return '请填写有效的 IP 地址或 CIDR，最多 256 项';
  }
  const password = config.lanSharingPassword;
  if ((config.allowConnectionFromLan || config.localProxyAuth) &&
    (typeof password !== 'string' || !password.trim())) {
    return '局域网共享和本机认证需要代理密码';
  }
  if (password !== undefined && (typeof password !== 'string' || (password.length > 0 &&
    (Array.from(password).length < 4 || byteCount(password) > 255 || /[\x00-\x1f\x7f-\x9f]/.test(password))))) {
    return '代理密码至少 4 个字符，最多 255 字节';
  }
  return '';
}

// The VPN allowlist is applied before a packet can reach a routing rule.
// Use only the effective list, never a remembered list for the other mode.
export function entersVpn(mode: string, apps: string[], bundleName: string): boolean {
  return mode === 'all' || (mode === 'include' && apps.includes(bundleName)) ||
    (mode === 'exclude' && !apps.includes(bundleName));
}

export function sourcePolicyIssue(config: AppSettings): string {
  if (config.appMode === 'all') {
    return '';
  }
  for (const rule of config.rules) {
    if (rule.enabled && rule.packageNames?.some((name: string): boolean =>
      !entersVpn(config.appMode, config.apps, name))) {
      return '「' + rule.name + '」的来源应用未全部经过 VPN。请在分应用路由中纳入这些应用，或先停用该规则。';
    }
  }
  return '';
}

export function validateSettings(config: AppSettings, self: string): string {
  return validateStoredSettings(config, self) || sourcePolicyIssue(config);
}

// A legacy conflict must not lock the user out of the settings needed to
// correct it. Never silently remove conditions or rewrite the stored list.
function validateStoredSettings(config: AppSettings, self: string): string {
  if (!config || !['system', 'light', 'dark', 'black'].includes(config.theme) ||
    (config.memoryLimit !== undefined && typeof config.memoryLimit !== 'boolean') ||
    (config.haptics !== undefined && typeof config.haptics !== 'boolean') ||
    (config.noticeSpeed !== undefined && typeof config.noticeSpeed !== 'boolean') ||
    (config.noticeNames !== undefined && typeof config.noticeNames !== 'boolean') ||
    typeof config.notify !== 'boolean' || typeof config.ipv6 !== 'boolean' || typeof config.bypassLan !== 'boolean' ||
    !OUTBOUNDS.includes(config.final)) {
    return '设置格式不正确';
  }
  // Validate before trimming. Never silently accept a terminal CR/LF in a header.
  if (config.userAgent !== undefined && (typeof config.userAgent !== 'string' ||
    config.userAgent.length > 512 || /[^\x20-\x7e]/.test(config.userAgent))) {
    return 'User-Agent 仅支持可打印的 ASCII 字符，最多 512 个字符';
  }
  const extras = validateListeners(config) || validateRouting(config) || validateExtras(config);
  if (extras) {
    return extras;
  }
  if ((config.strictRoute !== undefined && typeof config.strictRoute !== 'boolean') ||
    (config.tunImplementation !== undefined && !TUN_STACKS.includes(config.tunImplementation)) ||
    (config.certificateStore !== undefined && !TRUST_STORES.includes(config.certificateStore))) {
    return '请检查网络栈、严格路由和证书库设置';
  }
  if (config.tunExcludeRanges !== undefined) {
    const ranges = config.tunExcludeRanges;
    if (!Array.isArray(ranges) || ranges.length > 256 || ranges.some((entry: string): boolean =>
      typeof entry !== 'string' || !validTunnelRange(entry.replace(/^!/, '')))) {
      return '排除网段请填写 IP 或 CIDR，不能使用 /0，最多 256 项';
    }
    const names = new Set(ranges.map((entry: string): string => entry.replace(/^!/, '').toLowerCase()));
    if (names.size !== ranges.length) {
      return '排除网段重复';
    }
  }
  if (!bounded(config.mtu, 1280, 1500)) {
    return 'MTU 应为 1280 至 1500 字节';
  }
  if (!validTarget(config.testUrl)) {
    return '请填写不含账号密码的 HTTPS 测试地址';
  }
  if (!bounded(config.timeoutMs, 1000, 30000) || !bounded(config.intervalSec, 30, 86400) ||
    !bounded(config.toleranceMs, 0, 10000) || !bounded(config.concurrency, 1, 16)) {
    return '请检查自动选择参数';
  }
  if (!uniqueStrings(config.quickItems, QUICK_ITEMS.length) ||
    (config.quickItems.length === 0 && !config.killSwitchInQuickSettings) ||
    !config.quickItems.every((item: string): boolean => QUICK_ITEMS.includes(item))) {
    return '请至少保留一项快速设置';
  }
  const appError = validateApps(config.appMode, config.apps, self);
  if (appError) {
    return appError;
  }
  if (config.appLists !== undefined && (!validAppLists(config.appLists, self) ||
    (config.appMode !== 'all' && (config.appMode !== config.appLists.mode ||
    JSON.stringify(currentApps(config.appLists)) !== JSON.stringify(config.apps))))) {
    return '请检查分应用路由名单';
  }
  if (!Array.isArray(config.rules) || config.rules.length > 128) {
    return '最多保存 128 条规则';
  }
  const ids = new Set<string>();
  const available = (config.ruleSets ?? []).map((s: RuleSet): string => s.file).concat(BUILTIN_FILES);
  for (const rule of config.rules) {
    const issue = validateRule(rule, self);
    if (issue) {
      return issue;
    }
    if (ids.has(rule.id)) {
      return '规则标识重复';
    }
    if (rule.enabled && rule.packageNames?.length && config.serviceMode === 'proxy') {
      return '按来源应用匹配需要 VPN 模式，请先停用相关规则';
    }
    if (rule.enabled && rule.packageNames?.length && rule.proxyFilter?.trim() && config.chainStatus === 'extra_security') {
      return '安全链不支持为来源应用指定节点，请先清除节点筛选';
    }
    ids.add(rule.id);
    if (rule.ruleSets?.some((file: string): boolean => !available.includes(file))) {
      return '规则引用的规则集不存在';
    }
  }
  if (config.ruleOrder !== undefined && (!uniqueStrings(config.ruleOrder, 148) ||
    config.ruleOrder.some((id: string): boolean => id !== 'builtin:bypassRegion' && !routingKeys(config).includes(id)))) {
    return '规则顺序无效';
  }
  if (config.ruleChoices !== undefined && (!Array.isArray(config.ruleChoices) || config.ruleChoices.length > 512 ||
    config.ruleChoices.some((c: RuleChoice): boolean => !c || typeof c.filter !== 'string' ||
      !c.filter || byteCount(c.filter) > 512 || !['node', 'auto', 'balance'].includes(c.mode) ||
      typeof c.node !== 'string' || byteCount(c.node) > 1024 || (c.mode === 'node' && !c.node) ||
      typeof c.profile !== 'string' || !c.profile))) {
    return '请选择有效的规则节点';
  }
  if (byteCount(JSON.stringify(config)) > 4 * 1024 * 1024) {
    return '设置超过 4 MB，请减少规则数量';
  }
  return '';
}

// Per-process connection, never a cached settings object. The extension reads
// the latest committed row on every start, independently of the UI process.
let opening: Promise<relationalStore.RdbStore> | undefined;

// Keep the original encrypted databases intact if the OS can no longer
// open them. Both processes read the same non-secret namespace flag.
const DATABASE_SCOPE = 'hdy_store_scope';
const SECONDARY = 'secondary';
const ORIGINAL_FILES: string[] = ['settings.db', 'profiles.db', 'rule-library.db', 'routing-apps.db'];
let activeSettingsFile: string = '';
export const SETTINGS_UNAVAILABLE = '无法打开设置库，请解锁设备后重试';

export async function databaseName(context: common.Context, name: string): Promise<string> {
  try {
    const prefs = await preferences.getPreferences(context.getApplicationContext(), { name: DATABASE_SCOPE });
    return (await prefs.get(SECONDARY, false)) === true ? 'secondary-' + name : name;
  } catch {
    throw new Error('暂时无法读取配置库位置');
  }
}

export async function startSeparateStores(context: common.UIAbilityContext): Promise<void> {
  if (opening) {
    throw new Error('配置库正在使用');
  }
  try {
    const prefs = await preferences.getPreferences(context.getApplicationContext(), { name: DATABASE_SCOPE });
    if (await prefs.get(SECONDARY, false) === true) {
      return;
    }
    // Test every new encrypted file before publishing its namespace.
    for (const name of ORIGINAL_FILES) {
      const owner = name === 'routing-apps.db' ? context : context.getApplicationContext();
      const store = await relationalStore.getRdbStore(owner, {
        name: 'secondary-' + name, securityLevel: relationalStore.SecurityLevel.S3, encrypt: true
      });
      await store.close();
    }
    try {
      await prefs.put(SECONDARY, true);
      await prefs.flush();
    } catch {
      await prefs.put(SECONDARY, false);
      await prefs.flush();
      throw new Error('配置库未切换');
    }
  } catch {
    throw new Error('无法保存配置库位置');
  }
}

async function storeExists(owner: common.Context, name: string): Promise<boolean> {
  try {
    return await fileIo.access(owner.databaseDir + '/rdb/' + name);
  } catch {
    throw new Error('无法核对配置库');
  }
}

// Only offer cleanup after the replacement settings database has been opened.
// Check the path of a known live file before interpreting absence as deletion.
export async function hasOldStores(context: common.UIAbilityContext): Promise<boolean> {
  if (activeSettingsFile !== 'secondary-settings.db' ||
    await databaseName(context, 'settings.db') !== activeSettingsFile) {
    return false;
  }
  for (const name of ORIGINAL_FILES) {
    const owner = name === 'routing-apps.db' ? context : context.getApplicationContext();
    if (!await storeExists(owner, 'secondary-' + name)) {
      throw new Error('未找到当前加密库');
    }
  }
  for (const name of ORIGINAL_FILES) {
    const owner = name === 'routing-apps.db' ? context : context.getApplicationContext();
    if (await storeExists(owner, name)) {
      return true;
    }
  }
  return false;
}

export async function removeOldStores(context: common.UIAbilityContext): Promise<void> {
  if (!await hasOldStores(context)) {
    throw new Error('没有可删除的旧库');
  }
  for (const name of ORIGINAL_FILES) {
    const owner = name === 'routing-apps.db' ? context : context.getApplicationContext();
    if (await storeExists(owner, name)) {
      try {
        await relationalStore.deleteRdbStore(owner, name);
      } catch {
        throw new Error('旧库未完全删除');
      }
    }
  }
  if (await hasOldStores(context)) {
    throw new Error('仍有旧库未删除');
  }
}

async function open(context: common.Context): Promise<relationalStore.RdbStore> {
  try {
    const name = await databaseName(context, 'settings.db');
    const db = await relationalStore.getRdbStore(context.getApplicationContext(), {
      name, securityLevel: relationalStore.SecurityLevel.S3, encrypt: true
    });
    await db.executeSql('CREATE TABLE IF NOT EXISTS settings (id INTEGER PRIMARY KEY, payload TEXT NOT NULL)');
    activeSettingsFile = name;
    return db;
  } catch {
    throw new Error(SETTINGS_UNAVAILABLE);
  }
}

async function database(context: common.Context): Promise<relationalStore.RdbStore> {
  if (!opening) {
    opening = open(context).catch((error: Error) => {
      opening = undefined;
      throw error;
    });
  }
  return opening;
}

export async function loadSettings(context: common.Context, onEmpty?: () => void): Promise<AppSettings> {
  const db = await database(context);
  try {
    const rows = await db.queryByStep('SELECT payload FROM settings WHERE id=1');
    try {
      if (!rows.goToNextRow()) {
        onEmpty?.();
        return defaultSettings();
      }
      const config = JSON.parse(rows.getString(0)) as AppSettings;
      if (validateStoredSettings(config, context.applicationInfo.name)) {
        throw new Error('Invalid settings');
      }
      config.haptics = config.haptics ?? false;
      config.memoryLimit = config.memoryLimit ?? false;
      config.strictRoute = config.strictRoute ?? true;
      config.tunExcludeRanges = config.tunExcludeRanges ?? defaultTunnelRanges();
      config.tunImplementation = config.tunImplementation ?? 'gvisor';
      // Before store selection, transport TLS used the platform root pool.
      config.certificateStore = config.certificateStore ?? 'system';
      config.killSwitch = config.killSwitch ?? false;
      config.killSwitchAllowLan = config.killSwitchAllowLan ?? true;
      config.killSwitchCustomRouting = config.killSwitchCustomRouting ?? false;
      config.killSwitchHold = config.killSwitchHold ?? true;
      config.killSwitchInQuickSettings = config.killSwitchInQuickSettings ?? false;
      config.directDns = config.directDns ?? 'alidns';
      config.splitDns = config.splitDns ?? false;
      config.fakeDns = config.fakeDns ?? false;
      config.dnsStrategy = normalizeDnsStrategy(config.dnsStrategy);
      config.directDnsStrategy = normalizeDnsStrategy(config.directDnsStrategy);
      config.cnDirect = config.cnDirect ?? false;
      config.routeRegion = config.routeRegion ?? 'cn';
      config.blockAds = config.blockAds ?? false;
      config.ruleSets = config.ruleSets ?? [];
      config.ruleUpdateHours = config.ruleUpdateHours ?? 120;
      config.userAgent = config.userAgent?.trim() ?? '';
      config.autoMode = normalizeAutoMode(config.autoMode);
      config.autoRegions = config.autoRegions ?? [];
      config.preferSameRegion = config.preferSameRegion ?? false;
      config.balancerStrategy = config.balancerStrategy ?? '';
      config.intervalCustom = hasCustomInterval(config);
      config.transferCheck = config.transferCheck ?? false;
      config.uploadBytes = config.uploadBytes ?? 0;
      config.downloadBytes = config.downloadBytes ?? 0;
      config.chainStatus = config.chainStatus ?? 'off';
      config.chainMode = config.chainMode ?? 'profile';
      config.chainConsent = config.chainConsent ?? '';
      config.psiphonRegion = config.psiphonRegion ?? '';
      config.chainProfileId = config.chainProfileId ?? '';
      config.chainNode = config.chainNode ?? '';
      config.tlsFragment = config.tlsFragment ?? false;
      config.tlsFragmentPackets = config.tlsFragmentPackets ?? 'tlshello';
      config.tlsFragmentSize = config.tlsFragmentSize ?? '10-30';
      config.tlsFragmentSleep = config.tlsFragmentSleep ?? '2-8';
      config.tlsMixedSniCase = config.tlsMixedSniCase ?? false;
      config.tlsPadding = config.tlsPadding ?? false;
      config.tlsPaddingSize = config.tlsPaddingSize ?? '1-1500';
      return config;
    } finally {
      rows.close();
    }
  } catch {
    throw new Error('读取设置失败，请检查设置或恢复默认值');
  }
}

export async function loadIdentity(context: common.Context): Promise<SubscriptionIdentity> {
  const db = await database(context);
  try {
    const rows = await db.queryByStep('SELECT payload FROM settings WHERE id=2');
    try {
      if (!rows.goToNextRow()) {
        return defaultIdentity();
      }
      const identity = JSON.parse(rows.getString(0)) as SubscriptionIdentity;
      if (!validIdentity(identity)) {
        throw new Error('Invalid identity');
      }
      return identity;
    } finally {
      rows.close();
    }
  } catch {
    throw new Error('无法读取订阅标识，请检查设置或恢复默认值');
  }
}

export async function saveSettings(context: common.Context, value: AppSettings,
  identity?: SubscriptionIdentity): Promise<void> {
  const issue = validateSettings(value, context.applicationInfo.name);
  if (issue) {
    throw new Error(issue);
  }
  const persisted = copySettings(value);
  persisted.bestIndex = undefined;
  const payload = JSON.stringify(persisted);
  if (identity && !validIdentity(identity)) {
    throw new Error('设备标识需为 1–256 个可见 ASCII 字符，不能包含空格');
  }
  const db = await database(context);
  try {
    if (identity) {
      // Commit the User-Agent and the opt-in atomically in separate rows.
      await db.executeSql('INSERT OR REPLACE INTO settings (id, payload) VALUES (1, ?), (2, ?)',
        [payload, JSON.stringify(identity)]);
    } else {
      await db.executeSql('INSERT OR REPLACE INTO settings (id, payload) VALUES (1, ?)', [payload]);
    }
  } catch {
    throw new Error('设置未保存，请重试');
  }
}
