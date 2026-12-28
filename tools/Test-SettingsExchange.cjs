// Run with the DevEco SDK TypeScript compiler. No device data or external requests.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const modules = {
  '@kit.ArkTS': { util: { TextEncoder: { create: () => ({ encodeInto: text => new TextEncoder().encode(text) }) } },
    url: { URL: { parseURL: input => new URL(input) } } },
  '@kit.CoreFileKit': {}, '@kit.ArkData': {}, '@kit.AbilityKit': {}
};
function load(name) {
  if (modules[name]) return modules[name];
  const text = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/settings', name + '.ets'), 'utf8');
  const js = ts.transpileModule(text, { compilerOptions: { target: ts.ScriptTarget.ES2021,
    module: ts.ModuleKind.CommonJS } }).outputText;
  const exports = modules[name] = {};
  new Function('exports', 'require', js)(exports, load);
  return exports;
}
const { defaultSettings, copySettings, QUICK_ITEMS } = load('./SettingsStore');
const { previewPreferences, exportPreferences } = load('./SettingsExchange');
const { copyProviderHops } = load('./ProviderOptions');
assert.deepEqual(defaultSettings().quickItems, ['mode', 'share', 'extra', 'unblocker']);
const read = (text, base = defaultSettings()) => previewPreferences(base, text, 'org.example.self');
const custom = { ...defaultSettings(), quickItems: QUICK_ITEMS, dns: 'cloudflare', directDns: 'alidns',
  tlsPadding: true, tlsFragment: true, ipv6: true, ipv6Mode: 'prefer_ipv6', intervalSec: 600, testUrl: 'https://private.example/test',
  providerHops: copyProviderHops(), lanSharingAllowedIps: ['192.0.2.1'], localProxyAuth: true,
  lanSharingPassword: 'local-example', userAgent: 'test-private', chainProfileId: 'private-id', chainNode: 'private-node' };
custom.providerHops.unblocker['license-key'] = 'example-private-license';
custom.providerHops.extraSecurity['region'] = 'JP';
custom.providerHops.keepServer = true;
const snapshot = JSON.stringify(custom);
const anon = exportPreferences(custom, true);
const all = exportPreferences(custom, false);
assert.doesNotMatch(anon, /example|private|192\.0\.2|license-key|psiphon|"unblocker":|lan-sharing-password|user-agent/);
assert.match(all, /example-private-license/);
assert.doesNotMatch(all, /private-node|private-id|chainConsent|killSwitchHold/);
const redacted = read(anon).value;
assert.equal(redacted.dns, 'cloudflare');
assert.equal(redacted.directDns, 'alidns');
assert.equal(redacted.tlsPadding, true);
assert.equal(redacted.ipv6Mode, 'prefer_ipv6');
assert.equal(redacted.localProxyAuth, false);
assert.deepEqual(redacted.quickItems, QUICK_ITEMS);
const restored = read(all).value;
assert.equal(restored.lanSharingPassword, custom.lanSharingPassword);
assert.equal(restored.providerHops.keepServer, true);
assert.equal(restored.providerHops.extraSecurity.region, 'JP');
assert.equal(restored.providerHops.unblocker['license-key'], custom.providerHops.unblocker['license-key']);
assert.equal(restored.chainStatus, 'off');
assert.equal(restored.chainConsent, '');
assert.equal(restored.userAgent, 'test-private');
assert.equal(JSON.stringify(custom), snapshot);
assert.doesNotMatch(exportPreferences({ ...custom, dns: 'https://private.example/abc',
  directDns: 'udp://192.0.2.2' }, true), /private|192\.0\.2/);
console.log('PASS anonymous and full settings, no profile references or grants, custom DNS redaction');
const limited = {...defaultSettings(), autoRegions:['JP','HK'], preferSameRegion:true,
  observedExit:'private-exit', flags:[{index:0,server:'private-server',exit:'private-exit'}]};
for (const anonymous of [false,true]) {
  const text = exportPreferences(limited, anonymous);
  assert.doesNotMatch(text, /private-exit|private-server/);
  const restored = read(text).value;
  assert.deepEqual(restored.autoRegions, ['JP','HK']);
  assert.equal(restored.preferSameRegion, true);
}
assert.deepEqual(read('{"mtu":1350}', limited).value.autoRegions, ['JP','HK']);
assert.deepEqual(read('{"harmony":{"auto-regions":[" Jp ","hk","JP"]}}').value.autoRegions, ['JP','HK']);
assert.match(read('{"harmony.auto-regions":[]}', limited).warning, /不再限制地区/);
for (const invalid of ['JP', null, ['DE','XX'], [''], [false], ['ß']]) {
  assert.throws(() => read(JSON.stringify({'harmony.auto-regions':invalid}), limited));
}
assert.throws(() => read('{"harmony":{"prefer-same-region":"false"}}', limited));
assert.deepEqual(limited.autoRegions, ['JP','HK']);
console.log('PASS region policy migration, normalization and invalid region rejection');
const sourceRule = {id:'rule1',enabled:true,name:'example',outbound:'block',network:'all',
  domains:[],domainSuffixes:[],domainKeywords:[],ipCidrs:[],ports:[],packageNames:['org.example.local']};
for (const anonymous of [true,false]) {
  assert.doesNotMatch(exportPreferences({...defaultSettings(),rules:[sourceRule]},anonymous), /org\.example\.local|packageNames/);
}
const withRules = JSON.stringify({mtu:1380, 'route-rule':[sourceRule], rules:[sourceRule],packageNames:sourceRule.packageNames});
assert.deepEqual(read(withRules).value.rules,[]);
const disabled = {...sourceRule,enabled:false};
const preserved = read(withRules,{...defaultSettings(),rules:[disabled]}).value.rules[0];
assert.equal(preserved.enabled,false);
assert.deepEqual(preserved.packageNames,disabled.packageNames);
console.log('PASS settings migration cannot export, insert or enable a source application grant');
// Android v6.2.1 ConfigOptions.singboxConfigOptions, serialized by SingboxConfigOption.toJson().
// Keep this fixture independent of the HarmonyOS exporter. In particular, the default
// region uses a bare DNS IP, the interval is in seconds and unused WARP blocks are null.
const android621 = {
  region: 'other', 'resolve-destination': true, 'block-quic': true, 'default-outbound': 'proxy',
  'enable-tun': true, 'ipv6-mode': 'ipv4_only', mtu: 9000, 'kill-switch': false,
  'remote-dns-address': 'tcp://8.8.8.8', 'direct-dns-address': '1.1.1.1',
  'remote-dns-domain-strategy': '', 'direct-dns-domain-strategy': '', 'enable-fake-dns': false,
  'mixed-port': 12334, 'enable-mixed-port': true, 'local-proxy-in-vpn': false, 'local-proxy-auth': false,
  'allow-connection-from-lan': false, 'lan-sharing-port': 12338, 'lan-sharing-password': '',
  'lan-sharing-allowed-ips': [], 'default-proxy': 'lowest', 'url-test-interval': 600,
  'connection-test-url': 'http://captive.apple.com/hotspot-detect.html',
  'transfer-check': { enable: false, 'upload-bytes': 0, 'download-bytes': 0 },
  'tls-tricks': {
    'enable-fragment': false, 'fragment-size': '10-30', 'fragment-sleep': '2-8',
    'mixed-sni-case': false, 'enable-padding': false, 'padding-size': '1-1500',
    'spoof-sni': '', 'spoof-method': 'fake-ttl', 'spoof-ttl': 0
  },
  'chain-status': 'off', 'psiphon-keep-server': false,
  'extra-security': {
    mode: 'warp_auto', profile: { id: null },
    warp: { 'license-key': '', endpoint: 'profile', 'clean-ip': '', 'clean-port': 0, mtu: 0, masque: null, awg: null },
    psiphon: { region: 'AUTO', 'protocol-mode': 'auto', 'osl-root-url': '' }
  },
  unblocker: {
    mode: 'psiphon', profile: { id: null },
    warp: {
      'license-key': '', endpoint: 'scan', 'clean-ip': '', 'clean-port': 0, mtu: 0,
      scanner: null, masque: null, awg: null, noise: '', 'noise-mode': '', 'noise-size': '', 'noise-delay': ''
    },
    psiphon: { region: 'AUTO', 'protocol-mode': 'auto', 'osl-root-url': '', 'conduit-pairing-id': '', 'beast-mode': false }
  }
};
const device = { ...custom, mtu: 1420, dnsStrategy: 'prefer_ipv6', directDnsStrategy: 'prefer_ipv4',
  transferCheck: true, uploadBytes: 1024, downloadBytes: 2048, autoMode: 'gaming', intervalSec: 60,
  tlsFragmentSize: '12-24', tlsFragmentSleep: '3-6', tlsPaddingSize: '1-100', tlsMixedSniCase: true };
const { value: migrated, warning: migrationWarning } = read(JSON.stringify(android621), device);
assert.match(migrationWarning, /MTU.*HTTPS/);
assert.equal(migrated.mtu, device.mtu);
assert.equal(migrated.testUrl, device.testUrl);
assert.equal(migrated.lanSharingPassword, device.lanSharingPassword);
assert.equal(migrated.lanSharingAllowedIps.length, 0);
assert.equal(migrated.localProxyAuth, false);
assert.equal(migrated.serviceMode, 'tun');
assert.equal(migrated.routeRegion, 'other');
assert.equal(migrated.dns, 'tcp://8.8.8.8');
assert.equal(migrated.directDns, '1.1.1.1');
assert.equal(migrated.dnsStrategy, 'auto');
assert.equal(migrated.directDnsStrategy, 'auto');
assert.equal(migrated.ipv6, false);
assert.equal(migrated.autoMode, 'lowest');
assert.equal(migrated.intervalSec, 600);
assert.equal(migrated.chainStatus, 'off');
assert.equal(migrated.chainConsent, '');
assert.equal(migrated.chainProfileId, device.chainProfileId);
assert.equal(migrated.providerHops.keepServer, false);
assert.equal(migrated.providerHops.unblocker['license-key'], device.providerHops.unblocker['license-key']);
assert.equal(migrated.providerHops.extraSecurity.tunnel, 'warp_auto');
assert.equal(migrated.providerHops.extraSecurity.region, '');
assert.equal(migrated.providerHops.unblocker.endpoint, 'scan');
assert.equal(migrated.providerHops.unblocker['protocol-mode'], 'auto');
assert.equal(migrated.providerHops.unblocker['beast-mode'], 'false');
const portable = JSON.parse(exportPreferences(migrated, false));
assert.deepEqual(portable['transfer-check'], android621['transfer-check']);
for (const key of ['enable-fragment', 'fragment-size', 'fragment-sleep', 'mixed-sni-case', 'enable-padding', 'padding-size']) {
  assert.equal(portable['tls-tricks'][key], android621['tls-tricks'][key], key);
}
// Android's anonymous options omit keys entirely, so importing them must preserve local credentials.
const androidPublic = structuredClone(android621);
delete androidPublic['lan-sharing-password'];
delete androidPublic['extra-security'].warp['license-key'];
delete androidPublic.unblocker.warp['license-key'];
const publicImport = read(JSON.stringify(androidPublic), device).value;
assert.equal(publicImport.providerHops.unblocker['license-key'], device.providerHops.unblocker['license-key']);
assert.equal(publicImport.lanSharingPassword, device.lanSharingPassword);
assert.equal(JSON.stringify(custom), snapshot);
console.log('PASS Android v6.2.1 defaults, WARP and Psiphon, transfer, TLS and anonymous options');
const old = { ...defaultSettings(), theme: 'dark', killSwitch: true, killSwitchHold: true };
const android = {
  'remote-dns-address': 'tcp://1.1.1.1', 'direct-dns-address': 'local',
  'direct-dns-domain-strategy': '', 'ipv6-mode': 'prefer_ipv6',
  'default-outbound': 'direct', 'enable-tun': true, 'transfer-check': { enable: true, 'download-bytes': 1024 },
  'tls-tricks': { 'enable-fragment': true, 'fragment-size': '20-40' },
  'allow-connection-from-lan': true, 'local-proxy-in-vpn': true,
  'kill-switch': false, 'killSwitchHold': false, 'chainConsent': 'warp',
  'quickItems': ['DROP'], 'profiles': ['DROP'], 'rules': [{enabled:true}], 'unknown': 1
};
const parsed = read(JSON.stringify(android), old);
assert.equal(parsed.value.dns, 'tcp://1.1.1.1');
assert.equal(parsed.value.directDns, 'local');
assert.equal(parsed.value.regionalDns, false);
assert.equal(parsed.value.tlsFragmentSize, '20-40');
assert.equal(parsed.value.directDnsStrategy, 'auto');
assert.equal(parsed.value.killSwitchHold, true);
assert.equal(parsed.value.killSwitch, true);
assert.equal(parsed.value.allowConnectionFromLan, false);
assert.equal(parsed.value.localProxyInVpn, false);
assert.equal(parsed.value.theme, 'dark');
assert.equal(parsed.value.profiles, undefined);
assert.deepEqual(parsed.value.rules, []);
assert.equal(parsed.value.chainConsent, '');
assert.match(parsed.warning, /直连/);
assert.match(parsed.warning, /测速/);
assert.equal(read('{"enable-tun":false}').value.serviceMode, 'proxy');
const androidDefaults = read(JSON.stringify({mtu:9000,'connection-test-url':'http://captive.apple.com/hotspot-detect.html',
  'enable-tun':true,'remote-dns-address':'tcp://8.8.8.8','local-proxy-auth':true,'lan-sharing-password':''}));
assert.equal(androidDefaults.value.mtu, 1500);
assert.match(androidDefaults.value.testUrl, /^https:/);
assert.equal(androidDefaults.value.enableMixedPort, false);
assert.match(androidDefaults.warning, /MTU.*HTTPS.*密码/);
assert.equal(read('{"enable-tun":false,"enable-mixed-port":false}').value.serviceMode, 'tun');
assert.equal(read('{"mtu":1350,"lan-sharing-password":""}', {...defaultSettings(),lanSharingPassword:'fixture'}).value.lanSharingPassword,'fixture');
const signed = { ...defaultSettings(), chainStatus:'unblocker', chainMode:'psiphon', chainConsent:'psiphon',
  psiphonRegion:'US', providerHops:{unblocker:{region:'US'},extraSecurity:{},keepServer:true} };
assert.equal(read('{"unblocker":{"psiphon":{"region":"DE"}}}', signed).value.chainConsent,'');
assert.equal(read('{"mtu":1440}', signed).value.chainConsent,'psiphon');
assert.throws(() => read('{"service-mode":"proxy"}', old));
assert.deepEqual(read('{"mtu":1500}').value, copySettings(defaultSettings()));
for (const text of ['{}', 'null', '[]', '0', 'invalid', ' '.repeat(1048577), '{"test":true}',
  '{"harmony":{"quick-items":[1]}}', '{"mtu":null}', '{"mtu":"1400"}', '{"mixed-port":70000}',
  '{"enable-tun":"false"}', '{"tls-tricks":42}', '{"region":"XX"}', '{"mtu":{}}',
  '{"__proto__":{"mtu":1200}}', '{"remote-dns-address":"file:///x"}']) assert.throws(() => read(text));
const tunnel = load('./TunnelOptions');
const routesConfig = { ...defaultSettings(), certificateStore: 'mozilla',
  tunExcludeRanges: ['192.0.2.111/24','2001:db8:1::1/48','198.51.100.1','!100.64.0.0/10'] };
const routes = tunnel.excludedRoutes(routesConfig);
assert.deepEqual(routes.map(r => [r.destination.address.address,r.destination.prefixLength,r.isExcludedRoute]),
  [['192.0.2.0',24,true],['198.51.100.1',32,true],['2001:db8:1:0:0:0:0:0',48,true]]);
assert.equal(routes[2].gateway.address, '');
const reordered = { ...routesConfig, tunExcludeRanges: routesConfig.tunExcludeRanges.slice().reverse() };
assert.deepEqual(tunnel.excludedRoutes(reordered), routes);
assert.equal(tunnel.tunnelRouteKey(reordered), tunnel.tunnelRouteKey(routesConfig));
assert.deepEqual(tunnel.excludedRoutes({ ...routesConfig, killSwitch: true }), []);
assert.deepEqual(tunnel.excludedRoutes({ ...routesConfig, serviceMode: 'proxy' }), []);
assert.equal(tunnel.tunnelRouteKey(defaultSettings()), tunnel.tunnelRouteKey({ ...routesConfig, killSwitch: true }));
assert.notEqual(tunnel.tunnelRouteKey(defaultSettings()), tunnel.tunnelRouteKey(routesConfig));
assert.doesNotMatch(exportPreferences(routesConfig, true), /192\.0\.2|100\.64|2001:db8/);
const migratedRoutes = read(exportPreferences(routesConfig, false));
assert.deepEqual(migratedRoutes.value.tunExcludeRanges, routesConfig.tunExcludeRanges);
assert.equal(migratedRoutes.value.certificateStore, 'mozilla');
assert.equal(defaultSettings().tunImplementation, 'gvisor');
for (const name of ['sing15', 'mixed', 'system', 'gvisor']) {
  const stack = read(JSON.stringify({ 'tun-implementation': name }));
  assert.equal(stack.value.tunImplementation, name);
  assert.equal(JSON.parse(exportPreferences(stack.value, false))['tun-implementation'], name);
  if (name !== 'gvisor') assert.match(stack.warning, /实验阶段/);
  assert.equal(tunnel.experimentalStack(defaultSettings(), stack.value), name === 'gvisor' ? '' : name);
  assert.equal(tunnel.experimentalStack(stack.value, stack.value), '');
  assert.equal(tunnel.experimentalStack(stack.value, defaultSettings()), '');
  assert.equal(tunnel.experimentalStack({tunImplementation:'mixed'}, stack.value),
    name === 'mixed' || name === 'gvisor' ? '' : name);
}
assert.match(migratedRoutes.warning, /3 个网段将绕过/);
for (const range of ['0.0.0.0/0','::/0','2001::1/129','192.0.2.1/-1','!!192.0.2.1','!192.0.2.1',1]) {
  assert.throws(() => read(JSON.stringify({'route-exclude-address':[range]})));
}
const skipped = read(JSON.stringify({ 'strict-route': true, 'clash-api-port':9090, 'unowned-tun':'block',
  'network-bonding': true, 'certificate-store':'unknown', 'tun-implementation':'unsupported',
  'direct-port': 9090, 'enable-direct-port': true, 'enable-redirect-port': true,
  'tls-tricks':{'spoof-sni':'private.example'}, mtu: 1480, 'sensitive-key': 1 }));
for (const label of ['严格路由','控制端口','未归属流量','多网并用','证书库','网络栈','TLS 伪装']) {
  assert.ok(skipped.warning.includes(label));
}
assert.equal(skipped.warning.match(/直连端口/g).length, 1);
assert.match(skipped.warning, /重定向端口/);
assert.doesNotMatch(skipped.warning, /private|sensitive|9090/);
assert.equal(skipped.value.certificateStore, defaultSettings().certificateStore);
assert.equal(skipped.value.mtu,1480);
assert.throws(() => read('{"network-bonding":true}'), /多网并用/);
console.log('PASS Android nested options, untrusted imports, validation, traffic warnings, protection and listener guards');

// Run the production save and import actions with deterministic dialog responses.
function action(owner, start, end, env) {
  const file = fs.readFileSync(path.join(__dirname,'../entry/src/main/ets/settings',owner+'.ets'),'utf8');
  const code = file.slice(file.indexOf(start),file.indexOf(end,file.indexOf(start)));
  const js = ts.transpileModule('class Action {' + code + '}',
    {compilerOptions:{target:ts.ScriptTarget.ES2021}}).outputText;
  return new (new Function(...Object.keys(env),js+'\nreturn Action;')(...Object.values(env)))();
}
async function approvalTests() {
  const env = {...load('./SettingsStore'),...tunnel, previewPreferences,
    core:{readPaste:async()=>['{"tun-implementation":"system"}']}};
  let prompt;
  const saves = [];
  const page = Object.assign(action('SettingsEditors','  private commit()','  @Builder',env),{
    config:defaultSettings(),inbound:true,mtu:'1500',stackName:'mixed',ranges:[],rangeText:'',
    selfBundle:'org.example.self',text:s=>s,onCommit:next=>saves.push(next.tunImplementation),
    getUIContext:()=>({showAlertDialog:dialog=>{prompt=dialog;}})});
  page.commit();
  assert.match(prompt.message,/mixed/);
  prompt.primaryButton.action();
  assert.deepEqual(saves,[]);
  page.commit();
  page.stackName='system';
  prompt.secondaryButton.action();
  assert.deepEqual(saves,[]);
  page.commit();
  prompt.secondaryButton.action();
  assert.deepEqual(saves,['system']);
  const incoming = Object.assign(action('SettingsTransfer','  private async read(','  private async write(',env),{
    config:defaultSettings(),selfBundle:'org.example.self',onDone:()=>{},
    getUIContext:()=>({getPromptAction:()=>({showToast:()=>{}})}),
    onSave:async next=>{saves.push(next.tunImplementation);return true;}});
  for (const answers of [[false],[true,false],[true,true]]) {
    const allow = answers.length===2 && answers[1];
    incoming.confirm=async()=>answers.shift();
    await incoming.read(false);
    assert.deepEqual(answers,[]);
    assert.equal(saves.length,allow?2:1);
    assert.equal(incoming.config.tunImplementation,'gvisor');
  }
  console.log('PASS experimental stack entry, stale action, cancelled import and explicit second approval');
}
approvalTests().catch(error=>{console.error(error);process.exitCode=1;});
