import { AppSettings, copySettings, DIRECT_DNS, DNS_KEYS, REMOTE_DNS, routeFamily, validateSettings,
  needsTransferConsent, transferBudget, setRegionalDns } from './SettingsStore';
import { copyProviderHops, providerValues, providerFromJson, providerJson } from './ProviderOptions';

// Only portable network preferences belong to a settings file. In particular,
// never serialize a ProfileStore, permissions, a device ID or the full model.
const OPTIONS: Record<string, string> = {
  'region': 'routeRegion', 'resolve-destination': 'resolveDestination', 'block-quic': 'blockQuic',
  'default-outbound': 'final', 'ipv6-mode': 'ipv6Mode', 'mtu': 'mtu', 'bypass-lan': 'bypassLan',
  'remote-dns-address': 'dns', 'direct-dns-address': 'directDns', 'remote-dns-domain-strategy': 'dnsStrategy',
  'direct-dns-domain-strategy': 'directDnsStrategy', 'enable-dns-routing': 'splitDns', 'enable-fake-dns': 'fakeDns',
  'block-ads': 'blockAds', 'default-proxy': 'autoMode', 'url-test-interval': 'intervalSec',
  'connection-test-url': 'testUrl', 'transfer-check.enable': 'transferCheck',
  'transfer-check.upload-bytes': 'uploadBytes', 'transfer-check.download-bytes': 'downloadBytes',
  'tls-tricks.enable-fragment': 'tlsFragment', 'tls-tricks.fragment-packets': 'tlsFragmentPackets',
  'tls-tricks.fragment-size': 'tlsFragmentSize', 'tls-tricks.fragment-sleep': 'tlsFragmentSleep',
  'tls-tricks.mixed-sni-case': 'tlsMixedSniCase', 'tls-tricks.enable-padding': 'tlsPadding',
  'tls-tricks.padding-size': 'tlsPaddingSize', 'mixed-port': 'mixedPort', 'enable-mixed-port': 'enableMixedPort',
  'local-proxy-auth': 'localProxyAuth', 'lan-sharing-port': 'lanSharingPort',
  'lan-sharing-password': 'lanSharingPassword', 'lan-sharing-allowed-ips': 'lanSharingAllowedIps',
  'harmony.regional-dns': 'regionalDns', 'harmony.dns-fallback': 'dnsFallback', 'harmony.region-direct': 'cnDirect',
  'harmony.system-direct': 'systemDirect', 'harmony.update-hours': 'ruleUpdateHours',
  'harmony.timeout-ms': 'timeoutMs', 'harmony.tolerance-ms': 'toleranceMs', 'harmony.concurrency': 'concurrency',
  'harmony.balancer': 'balancerStrategy', 'harmony.interval-custom': 'intervalCustom',
  'harmony.quick-items': 'quickItems', 'harmony.quick-protection': 'killSwitchInQuickSettings',
  'harmony.hide-proxy-on-pick': 'hideLocalProxyOnPick', 'harmony.user-agent': 'userAgent'
};

const PRIVATE: string[] = ['userAgent', 'lanSharingPassword', 'lanSharingAllowedIps', 'testUrl', 'localProxyAuth'];
const INVALID = '设置文件格式不正确';
const PRESETS: string[] = ['https://1.1.1.1/dns-query', 'https://8.8.8.8/dns-query',
  'https://9.9.9.9/dns-query', 'https://223.5.5.5/dns-query', 'https://119.29.29.29/dns-query'];

function objectMap(value: Object): Record<string, Object> {
  if (!value || Array.isArray(value) || typeof value !== 'object') {
    throw new Error(INVALID);
  }
  return value as Record<string, Object>;
}

function put(root: Record<string, Object>, path: string, value: Object): void {
  const keys = path.split('.');
  if (keys.length === 1) {
    root[path] = value;
    return;
  }
  if (!root[keys[0]]) {
    const nested: Record<string, Object> = {};
    root[keys[0]] = nested;
  }
  objectMap(root[keys[0]])[keys[1]] = value;
}

function read(root: Record<string, Object>, path: string): Object | undefined {
  const keys = path.split('.');
  if (keys.length === 1 || root[path] !== undefined || root[keys[0]] === undefined) {
    return root[path];
  }
  return objectMap(root[keys[0]])[keys[1]];
}

function dnsField(field: string): boolean {
  return field === 'dns' || field === 'directDns';
}

export function exportPreferences(config: AppSettings, anonymous: boolean): string {
  const values = config as Object as Record<string, Object>;
  const output = providerJson(config.providerHops, anonymous);
  for (const key of Object.keys(OPTIONS)) {
    const field = OPTIONS[key];
    let value = values[field];
    if (value === undefined || (anonymous && PRIVATE.includes(field))) {
      continue;
    }
    if (dnsField(field)) {
      const index = DNS_KEYS.indexOf(value as string);
      if (index >= 0) {
        put(output, 'harmony.' + field, value);
        value = PRESETS[index];
      } else if (anonymous && !REMOTE_DNS.includes(value as string) && !DIRECT_DNS.includes(value as string)) {
        continue;
      }
    } else if (field === 'ipv6Mode') {
      value = routeFamily(config);
    } else if ((field === 'directDnsStrategy' || field === 'dnsStrategy') && value === 'auto') {
      value = '';
    }
    put(output, key, value);
  }
  output['service-mode'] = config.serviceMode === 'proxy' ? 'proxy' : 'vpn';
  output['enable-tun'] = config.serviceMode !== 'proxy';
  if (!anonymous) {
    output['local-proxy-in-vpn'] = !!config.localProxyInVpn;
    output['allow-connection-from-lan'] = !!config.allowConnectionFromLan;
  }
  return JSON.stringify(output, null, 2);
}

export interface SettingsPreview {
  value: AppSettings;
  count: number;
  warning: string;
}

export function previewPreferences(config: AppSettings, source: string, bundle: string): SettingsPreview {
  if (source.length > 1024 * 1024) {
    throw new Error('设置文件不能超过 1 MB');
  }
  let root: Record<string, Object>;
  try {
    root = objectMap(JSON.parse(source.trim()) as Object);
  } catch {
    throw new Error('无法读取设置，请检查 JSON 格式');
  }
  const next = copySettings(config);
  const warnings: string[] = [];
  const fields = next as Object as Record<string, Object>;
  let count = 0;
  let privateFields = false;
  for (const key of Object.keys(OPTIONS)) {
    const field = OPTIONS[key];
    let value = read(root, key);
    if (value === undefined || value === null) {
      continue;
    }
    // The Android VPN defaults to MTU 9000 and an HTTP test endpoint.
    // Retain a working device value instead of rejecting an otherwise portable file.
    if (field === 'mtu' && typeof value === 'number' && Number.isInteger(value) && value > 1500 && value <= 65535) {
      warnings.push('MTU 超过 1500，保留当前值。');
      continue;
    }
    if (field === 'testUrl' && typeof value === 'string' && value.startsWith('http://')) {
      warnings.push('测速地址需使用 HTTPS，已保留原地址。');
      continue;
    }
    if (field === 'lanSharingPassword' && typeof value === 'string' && !value.trim()) {
      continue;
    }
    if (dnsField(field)) {
      const alias = read(root, 'harmony.' + field);
      const index = DNS_KEYS.indexOf(alias as string);
      if (index >= 0 && value === PRESETS[index]) {
        value = DNS_KEYS[index];
      }
    } else if (field === 'ipv6Mode') {
      if (value === 'ipv6_only') {
        value = 'prefer_ipv6';
      }
      next.ipv6 = value !== 'ipv4_only';
    } else if ((field === 'dnsStrategy' || field === 'directDnsStrategy') && value === '') {
      value = 'auto';
    }
    if (field === 'quickItems' || field === 'lanSharingAllowedIps') {
      if (!Array.isArray(value) || (value as Object[]).some((item: Object): boolean => typeof item !== 'string')) {
        throw new Error(INVALID);
      }
    } else if (typeof value === 'object' || (fields[field] !== undefined && typeof value !== typeof fields[field])) {
      throw new Error(INVALID);
    }
    fields[field] = value;
    privateFields = privateFields || PRIVATE.includes(field);
    count++;
  }
  if (root['direct-dns-address'] !== undefined && read(root, 'harmony.regional-dns') === undefined) {
    next.regionalDns = false;
  }
  if (root['region'] !== undefined && root['direct-dns-address'] === undefined) {
    setRegionalDns(next, next.routeRegion ?? 'other');
  }
  let mode = root['service-mode'];
  if (mode === undefined && typeof root['enable-tun'] === 'boolean') {
    mode = root['enable-tun'] ? 'vpn' : 'proxy';
  }
  if (mode !== undefined) {
    if (mode !== 'tun' && mode !== 'vpn' && mode !== 'proxy') {
      throw new Error('此服务模式在鸿蒙上不可用');
    }
    next.serviceMode = mode === 'proxy' ? 'proxy' : 'tun';
    count++;
  }
  const provider = providerFromJson(root);
  if (provider) {
    next.providerHops = providerFromJson(root, config.providerHops);
    const side = config.chainStatus ?? 'off';
    const before = copyProviderHops(config.providerHops);
    const after = copyProviderHops(next.providerHops);
    if (side !== 'off' && config.chainMode !== 'profile' &&
      (JSON.stringify(providerValues(before, side)) !== JSON.stringify(providerValues(after, side)) ||
        (config.chainMode === 'psiphon' && before.keepServer !== after.keepServer))) {
      next.chainStatus = 'off';
      next.chainMode = 'profile';
      next.chainConsent = '';
      next.psiphonRegion = '';
      next.chainGroup = false;
      warnings.push('服务商参数已变更，链式代理将关闭，需重新确认后启用。');
    }
    count++;
    privateFields = true;
  }
  if (!count) {
    throw new Error('没有可导入的网络设置');
  }
  // An import never grants permission to start listening or to use a provider.
  if (next.localProxyAuth && !next.lanSharingPassword?.trim()) {
    next.localProxyAuth = false;
    next.enableMixedPort = false;
    warnings.push('缺少代理密码，已关闭本机端口。');
  }
  if (next.serviceMode === 'proxy' && next.enableMixedPort === false) {
    next.serviceMode = 'tun';
    warnings.push('没有可用监听端口，使用 VPN 模式。');
  }
  if (next.serviceMode === 'proxy' && next.killSwitch) {
    throw new Error('断网保护已开启，无法切换到纯代理模式');
  }
  if (next.serviceMode === 'proxy' && config.serviceMode !== 'proxy') {
    warnings.push('将切换为纯代理，未设置代理的应用会直连。');
  }
  if (privateFields) {
    warnings.push('包含自定义地址、服务商或认证设置。');
  }
  if (next.final === 'direct' && config.final !== 'direct') {
    warnings.push('默认出站将改为直连。');
  }
  if (config.allowConnectionFromLan || config.localProxyInVpn ||
    root['allow-connection-from-lan'] === true || root['local-proxy-in-vpn'] === true) {
    next.allowConnectionFromLan = false;
    next.localProxyInVpn = false;
    warnings.push('共享和本地监听需另行开启。');
  }
  if (needsTransferConsent(config, next)) {
    warnings.push('测速每轮最多传输 ' + Math.ceil(transferBudget(next) / 1024) + ' KB，可能使用移动数据。');
  }
  const issue = validateSettings(next, bundle);
  if (issue) {
    throw new Error(issue);
  }
  return { value: next, count: count, warning: warnings.join('') };
}
