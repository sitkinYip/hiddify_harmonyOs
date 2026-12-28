// PowerShell: & .\tools\harmonyos-windows\scripts\Use-DevEco.ps1
//             node .\tools\Test-Settings.cjs
// Run production validation and SQL with isolated ArkTS module instances.
// No device or network. Encryption flags are checked but encryption is not emulated.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { DatabaseSync } = require('node:sqlite');
const { randomUUID } = require('node:crypto');
if (!process.env.DEVECO_SDK_HOME) throw Error('Run Use-DevEco.ps1 first.');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/settings/SettingsStore.ets'), 'utf8');
const body = ts.transpileModule(source, {
  compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
}).outputText;
const load = new Function('exports', 'require', body);
function loadRegionModule(file, dependencies = {}) {
  const text = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets', file + '.ets'), 'utf8');
  const js = ts.transpileModule(text, {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText;
  const result = {};
  new Function('exports', 'require', js)(result, id => dependencies[id]);
  return result;
}
const nodeRegion = loadRegionModule('components/NodeRegion');
const regions = loadRegionModule('settings/AutoRegions', {
  '../components/NodeRegion': nodeRegion,
  '@kit.LocalizationKit': { i18n: { System: { getDisplayCountry: (code, locale) =>
    new Intl.DisplayNames([locale], {type:'region'}).of(code) } } }
});
const provider = {};
const providerSource = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/settings/ProviderOptions.ets'), 'utf8');
new Function('exports', 'require', ts.transpileModule(providerSource, {
  compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
}).outputText)(provider, () => ({ url: { URL: { parseURL: text => new URL(text) } } }));
const self = 'org.example.self';
const context = { applicationInfo: { name: self }, databaseDir: '/data/test', getApplicationContext: () => context };

function fixture() {
  const db = new DatabaseSync(':memory:');
  const state = { db, cursors: 0, opens: [], locked: false, rejectWrites: false, files: new Set(), deleted: [] };
  const relationalStore = {
    SecurityLevel: { S3: 3 },
    async deleteRdbStore(ctx, name) {
      assert.equal(ctx, context);
      if (state.rejectDelete === name) throw Error('BUSY');
      assert.ok(state.files.delete(ctx.databaseDir + '/rdb/' + name));
      state.deleted.push(name);
    },
    async getRdbStore(ctx, config) {
      assert.equal(ctx, context);
      state.opens.push(config);
      if (state.locked) throw Error('PRIVATE_OPEN');
      state.files.add(ctx.databaseDir + '/rdb/' + config.name);
      return {
        async close() {},
        async executeSql(sql, args = []) {
          if (state.rejectWrites) throw Error('PRIVATE_WRITE');
          db.prepare(sql).run(...args);
        },
        async queryByStep(sql) {
          const statement = db.prepare(sql);
          statement.setReturnArrays(true);
          const values = statement.all();
          let index = -1;
          state.cursors++;
          return {
            goToNextRow: () => ++index < values.length,
            getString: col => values[index][col],
            close: () => state.cursors--
          };
        }
      };
    }
  };
  const kits = {
    './ProviderOptions': provider,
    '../components/NodeRegion': nodeRegion,
    '@kit.CoreFileKit': {fileIo: {access: async name => state.files.has(name)}},
    '@kit.AbilityKit': {},
    '@kit.ArkTS': {
      util: {
        generateRandomUUID: randomUUID,
        TextEncoder: { create: () => ({ encodeInto: text => new TextEncoder().encode(text) }) }
      },
      url: { URL: { parseURL: input => new URL(input) } }
    },
    '@kit.ArkData': { relationalStore, preferences: {
      async getPreferences(ctx, opts) {
        assert.equal(ctx, context);
        assert.equal(opts.name, 'hdy_store_scope');
        return {
          get: async (key, fallback) => state[key] ?? fallback,
          put: async (key, value) => { state[key] = value; },
          flush: async () => { state.flushed = true; }
        };
      }
    } }
  };
  state.process = () => {
    const store = {};
    load(store, key => kits[key]);
    return store;
  };
  return state;
}

function testValidation(store) {
  const { defaultSettings, newRule, validateSettings, validateRule, validateApps, splitEntries } = store;
  const valid = patch => validateSettings({ ...defaultSettings(), ...patch }, self);
  assert.equal(valid({}), '');
  assert.equal(defaultSettings().haptics, false);
  assert.equal(defaultSettings().memoryLimit, false);
  assert.equal(valid({ theme: 'black', memoryLimit: true }), '');
  assert.notEqual(valid({ memoryLimit: 'true' }), '');
  assert.equal(store.effectiveSettings({ ...defaultSettings(), memoryLimit: true }).memoryLimit, true);
  assert.equal(store.localProxyOpen(defaultSettings()), false);
  const sharing = { ...defaultSettings(), serviceMode: 'proxy', lanSharingPassword: 'fixture',
    localProxyAuth: true, allowConnectionFromLan: true, lanSharingAllowedIps: ['192.0.2.8', 'fd00::/8'] };
  assert.equal(valid(sharing), '');
  assert.equal(store.localProxyOpen(sharing), true);
  assert.deepEqual(store.copySettings(sharing), sharing);
  assert.notEqual(store.copySettings(sharing).lanSharingAllowedIps, sharing.lanSharingAllowedIps);
  assert.equal(store.effectiveSettings({ ...sharing, localProxyAuth: false, allowConnectionFromLan: false }).lanSharingPassword, undefined);
  for (const patch of [{serviceMode:'proxy',killSwitch:true},{mixedPort:12338},{mixedPort:0},{lanSharingPort:65536},
    {allowConnectionFromLan:true},{lanSharingAllowedIps:['192.0.2.3/88']},{lanSharingAllowedIps:['example.org']},
    {localProxyAuth:true},{lanSharingPassword:'ab'},{lanSharingPassword:'x'.repeat(256)},
    {localProxyAuth:true,lanSharingPassword:''},{allowConnectionFromLan:true,lanSharingPassword:''},
    {allowConnectionFromLan:true,lanSharingPassword:'    '}]) {
    assert.ok(valid(patch));
  }
  assert.equal(defaultSettings().userAgent, '');
  assert.equal(valid({ userAgent: 'Example/1.0 (HarmonyOS; test)', haptics: true }), '');
  assert.equal(valid({ userAgent: 'x'.repeat(512) }), '');
  for (const userAgent of [
    'agent\r\nX-Other: invalid', '\nagent', 'agent\r', 'a\tb', 'agent\x00', 'agent\x1f', 'agent\x7f',
    'agent\x80', 'agent\u2028', '测试', 'x'.repeat(513), 7, null
  ]) assert.match(valid({ userAgent }), /User-Agent/);
  for (const haptics of [1, null, 'false']) assert.ok(valid({ haptics }));
  assert.equal(valid({ theme: 'dark', appMode: 'exclude', apps: ['org.example.app'], bypassLan: true,
    mtu: 1280, dns: 'google', notify: true, final: 'block', testUrl: 'https://[2001:db8::1]:8443/probe' }), '');
  assert.equal(valid({ theme: 'light', dns: 'quad9', final: 'direct', quickItems: store.QUICK_ITEMS }), '');
  const set = { file: 'custom-a.srs', enabled: true, outbound: 'block', name: 'Ads', url: 'https://test.invalid/set' };
  assert.equal(valid({ ruleSets: [set], directDns: 'dnspod', dns: 'https://dns.test:443/q', splitDns: true,
    cnDirect: true, blockAds: false }), '');
  for (const patch of [{splitDns:1},{cnDirect:'true'},{blockAds:null},{directDns:'http://dns.test/'},
    {dns:'https://test.invalid/q?user=x'}, {dns:'https://name:test@test.invalid/'},
    {ruleSets:[set,set]}, {ruleSets:[{...set, url:'http://test.invalid/set'}]}, {ruleSets:[{...set,file:'../bad.json'}]},
    {ruleSets:[{...set,file:'geoip-cn.srs'}]}, {ruleSets:[{...set,outbound:'invalid'}]}]) assert.ok(valid(patch));
  console.log('PASS DNS, direct and ad blocking switches, immutable rule references and remote source validation');
  for (const [field, min, max] of [
    ['mtu', 1280, 1500], ['timeoutMs', 1000, 30000], ['intervalSec', 30, 86400],
    ['toleranceMs', 0, 10000], ['concurrency', 1, 16]
  ]) {
    for (const n of [min, max]) assert.equal(valid({ [field]: n }), '', field);
    for (const n of [min - 1, max + 1, min + 0.1, String(min), NaN, null]) assert.ok(valid({ [field]: n }), field);
  }
  for (const patch of [
    { final: 'invalid' }, { theme: 'unknown' }, { dns: 'other' }, { ipv6: 1 }, { notify: '1' },
    { rules: null }, { quickItems: [] }, { quickItems: ['lan', 'lan'] }, { quickItems: ['invalid'] }
  ]) assert.ok(valid(patch));
  for (const testUrl of [
    'http://example.test', 'https://', 'https:///empty', 'https://acct:password@example.test',
    'https://@example.test', 'https://example.test:0', 'https://example.test:65536', 'https://a\\b',
    'https://example.test/a b', 'https://example.test/%gg', 'https://a/x\x01', 'https://a/' + '测'.repeat(700)
  ]) assert.ok(valid({ testUrl }), 'invalid probe URL accepted');
  assert.deepEqual(splitEntries(' a,a;b\nc；c，d \t'), ['a', 'b', 'c', 'd']);
  const list = Array.from({ length: 256 }, (_, i) => 'org.example.app_' + i);
  assert.equal(validateApps('all', [], self), '');
  assert.equal(validateApps('exclude', list, self), '');
  assert.equal(validateApps('include', list.slice(1), self), '');
  for (const [mode, apps] of [
    ['include', list], ['exclude', list.concat('org.example.more')], ['include', []], ['exclude', []],
    ['all', [self]], ['exclude', [self]], ['bad', []], ['include', [list[0], list[0]]],
    ['exclude', ['_bad.app']], ['include', ['org.exa mple']], ['include', ['com.x..app']], ['all', [1]]
  ]) assert.ok(validateApps(mode, apps, self));

  const rule = patch => ({ ...newRule(), name: '测试', ...patch });
  assert.equal(validateRule(rule({ domainRegexes: ['foo{1,4}'], sourceIPCidrs: ['10.0.0.0/8'],
    sourcePorts: ['100:200'], protocols: ['quic'] })), '');
  for (const patch of [{sourcePorts:['0']}, {sourceIPCidrs:['10.0.0.0/36']}, {protocols:['raw']},
    {domainRegexes:['x'.repeat(513)]}]) assert.ok(validateRule(rule(patch)));
  assert.equal(validateRule(rule({ domains: ['a.example'], domainSuffixes: ['*.example', '.internal'],
    domainKeywords: ['test'], ports: ['1', '443', '80:90', '65535'], network: 'tcp', outbound: 'block',
    ipCidrs: ['::', '::1/128', '2001:db8::/32', '::ffff:192.0.2.1', '0.0.0.0/0', '192.0.2.255/32'] })), '');
  assert.equal(validateRule(rule({ network: 'udp' })), '');
  for (const patch of [
    {}, { name: ' ', network: 'tcp' }, { id: 2, network: 'udp' }, { network: 'ip' },
    { enabled: false }, { name: 'a'.repeat(81), ports: ['1'] }, { ports: [53] }, { ports: ['53', '53'] },
    { domains: list.concat('too.many') }, { domains: ['x'], outbound: 'invalid' }
  ]) assert.ok(validateRule(rule(patch)));
  for (const [field, bad] of Object.entries({
    domains: ['-example.org', 'a..b', 'a/b', 'a'.repeat(64), '*.example.com'],
    domainSuffixes: ['*', '*do.not', '..example.org'],
    domainKeywords: ['@', 'x/y', ':', 'a b', 'a\u0085', '一'.repeat(85)],
    ipCidrs: ['127.1', '256.0.0.0', '01.1.1.1', '10.0.0.1/33', '10.0.0.1/', '::/129', '2001::1::1',
      '::ffff:127.1', 'fe80::1%net0', 'a:b:c:d:e:f:1::2', '1:2:3:4:5:6:7:8:9', '10.0.0.0/-1'],
    ports: ['0', '65536', '80:', ':90', '90:80', '80:90:100', '90.1', '443/udp']
  })) {
    for (const value of bad) assert.ok(validateRule(rule({ [field]: [value] })), field + ' malformed');
  }
  const rules = Array.from({ length: 128 }, () => rule({ network: 'tcp' }));
  assert.equal(valid({ rules }), '');
  assert.ok(valid({ rules: rules.concat(rule({ network: 'udp' })) }));
  assert.ok(valid({ rules: [rules[0], rules[0]] }));
  const words = list.map((name, i) => '词'.repeat(75) + i);
  assert.match(valid({ rules: rules.map(item => ({ ...item, domainKeywords: words })) }), /4 MB/);
}

const addedFields = {
  killSwitch: false, killSwitchAllowLan: true, killSwitchCustomRouting: false,
  killSwitchHold: true, killSwitchInQuickSettings: false,
  fakeDns: false, dnsStrategy: 'auto', directDnsStrategy: 'auto', ruleUpdateHours: 120,
  autoMode: 'lowest', balancerStrategy: '', intervalCustom: false,
  autoRegions: [], preferSameRegion: false,
  transferCheck: false, uploadBytes: 0, downloadBytes: 0,
  chainStatus: 'off', chainMode: 'profile', chainConsent: '', psiphonRegion: '',
  chainProfileId: '', chainNode: '',
  tlsFragment: false, tlsFragmentPackets: 'tlshello', tlsFragmentSize: '10-30',
  tlsFragmentSleep: '2-8', tlsMixedSniCase: false, tlsPadding: false, tlsPaddingSize: '1-1500'
};

function testKillSwitch(store) {
  const { defaultSettings, validateSettings, effectiveSettings, showKillSwitchQuick, resetNetworkSettings } = store;
  const config = defaultSettings();
  assert.equal(showKillSwitchQuick(config), false);
  const custom = { ...config, appMode: 'include', apps: ['org.example.app'], cnDirect: true, splitDns: true,
    bypassLan: true, final: 'direct', rules: [{ ...store.newRule(), name: 'test', network: 'tcp', outbound: 'direct' }],
    ruleSets: [{ name: 'user', file: 'custom-test.srs', enabled: true, outbound: 'direct',
      url: 'https://rules.test.example/set', updatedAt: 12345 }] };
  for (const key of Object.keys(config).filter(key => key.startsWith('killSwitch'))) {
    for (const v of [0, 1, 'true', 'false', null]) {
      assert.match(validateSettings({ ...custom, [key]: v }, self), /断网保护/);
    }
  }
  assert.deepEqual(effectiveSettings(custom), custom);
  const enabled = { ...custom, killSwitch: true, killSwitchAllowLan: false };
  const active = effectiveSettings(enabled);
  assert.deepEqual(active, { ...enabled, cnDirect: false });
  assert.equal(validateSettings(active, self), '');
  assert.equal(showKillSwitchQuick(enabled), true);
  assert.deepEqual(effectiveSettings(active), active);
  assert.equal(enabled.cnDirect, true);
  active.apps.pop();
  active.rules[0].enabled = false;
  active.ruleSets[0].outbound = 'block';
  assert.deepEqual(enabled.apps, ['org.example.app']);
  assert.equal(enabled.rules[0].enabled, true);
  assert.equal(enabled.ruleSets[0].outbound, 'direct');
  const routing = { ...enabled, killSwitchCustomRouting: true, killSwitchHold: false, killSwitchInQuickSettings: true };
  assert.deepEqual(effectiveSettings(routing), routing);
  assert.deepEqual(resetNetworkSettings(routing), { ...defaultSettings(), killSwitch: true,
    killSwitchAllowLan: false, killSwitchHold: false, killSwitchCustomRouting: true, killSwitchInQuickSettings: true });
  assert.equal(showKillSwitchQuick({ ...routing, killSwitch: false }), true);
  assert.equal(validateSettings({ ...routing, quickItems: [] }, self), '');
  assert.ok(validateSettings({ ...enabled, quickItems: [] }, self));

  // Exercise the actual dialog actions shared by both settings entry points.
  const file = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/settings/KillSwitchEditor.ets'), 'utf8');
  const actions = file.slice(0, file.indexOf('  @Builder')).replace('export struct', 'export class')
    .replace(/@Component|@(State|Prop) |@Watch\('[^']+'\) /g, '') + '\n}';
  const js = ts.transpileModule(actions, {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText;
  const mod = {};
  const timers = new Set();
  const start = (callback, ms) => { assert.equal(ms, 5000); timers.add(callback); return callback; };
  new Function('exports', 'require', '$r', 'setInterval', 'clearInterval', js)(
    mod, name => name === './SettingsStore' ? store : {}, key => key, start, id => timers.delete(id));
  for (const quick of [false, true]) {
    const page = new mod.HdyKillSwitch();
    Object.assign(page, { config: custom, quick, visible: true,
      getUIContext: () => ({ showAlertDialog: options => { page.dialog = options; } }),
      onCommit: next => { page.config = next; page.restartTips(); }
    });
    page.toggle(true);
    assert.equal(page.config, custom);
    assert.match(page.dialog.message, /长按.*划掉/);
    page.dialog.primaryButton.action();
    assert.equal(page.config.killSwitch, false);
    page.toggle(true);
    page.dialog.secondaryButton.action();
    assert.equal(page.config.killSwitch, true);
    assert.equal(timers.size, quick ? 1 : 0);
    if (quick) {
      const [tick] = timers;
      tick();
      assert.match(page.quickTip(), /暂停国内直连/);
      tick();
      assert.match(page.quickTip(), /长按/);
    }
    page.change('routing', true);
    assert.match(page.dialog.message, /真实 IP/);
    page.dialog.primaryButton.action();
    assert.equal(page.config.killSwitchCustomRouting, false);
    page.change('routing', true);
    page.dialog.secondaryButton.action();
    assert.equal(effectiveSettings(page.config).cnDirect, true);
    page.change('lan', false);
    page.change('hold', false);
    page.change('quick', true);
    assert.deepEqual(page.config, routing);
    page.change('routing', false);
    assert.equal(effectiveSettings(page.config).cnDirect, false);
    page.toggle(false);
    assert.equal(effectiveSettings(page.config).cnDirect, true);
    assert.equal(timers.size, 0);
    page.toggle(true);
    assert.doesNotMatch(page.dialog.message, /长按/);
    page.dialog.secondaryButton.action();
    page.aboutToDisappear();
    assert.equal(timers.size, 0);
  }
  console.log('PASS kill switch defaults, consent, route projection, reset, scoped quick settings and timer cleanup');
}

function testDnsEditor(store) {
  const { defaultSettings, validateSettings, copySettings, DNS_STRATEGIES, RULE_UPDATE_INTERVALS } = store;
  const provided = defaultSettings();
  assert.equal(provided.ipv6Mode, 'ipv4_only');
  assert.equal(provided.ipv6, false);
  assert.equal(provided.resolveDestination, true);
  assert.equal(provided.dnsFallback, true);
  assert.equal(provided.dns, 'tcp://8.8.8.8');
  const plain = { ...provided, ipv6: true, ipv6Mode:'prefer_ipv4', splitDns:false, regionalDns:false, dns:'cloudflare' };
  for (const address of [...store.REMOTE_DNS, ...store.DIRECT_DNS, '127.0.0.1:53', '[2001:db8::1]:853', '2001:db8::2',
      'tls://example.invalid', 'quic://example.invalid:8853', 'udp://[2001:db8::23]:53', 'tcp://dns.invalid']) {
    assert.ok(store.validDns(address), address);
  }
  for (const address of ['127.1', '1.2.3.256', 'udp://127.0.0.1:0','tcp://[::1]:65536','tls://user@resolver.invalid',
      'tcp://dns.test/', 'udp://', 'http://dns.test', 'localhost', '8.8.8.8#x', 'https://dns.test/%00', '', null]) {
    assert.ok(!store.validDns(address), address);
  }
  assert.equal(store.routeFamily({ ipv6:true }), 'prefer_ipv4');
  assert.equal(store.routeFamily({ ipv6:true, ipv6Mode:'ipv6_only' }), 'prefer_ipv6');
  assert.equal(store.routeFamily({ ipv6:false }), 'ipv4_only');
  const legacy = { ...plain };
  for (const field of ['dnsFallback', 'regionalDns', 'ipv6Mode', 'resolveDestination']) delete legacy[field];
  assert.deepEqual(copySettings(legacy), legacy);
  const regional = copySettings(provided);
  store.setRegionalDns(regional, 'ir');
  assert.equal(regional.directDns, '1.1.1.1');
  store.setRegionalDns(regional, 'cn');
  assert.equal(regional.directDns, 'alidns');
  regional.regionalDns = false;
  store.setRegionalDns(regional, 'other');
  assert.equal(regional.directDns, 'alidns');
  for (const change of [{ ipv6Mode:'ipv4' }, { resolveDestination:1 }, { regionalDns:null }, { dnsFallback:'false' }]) {
    assert.ok(validateSettings({ ...provided, ...change }, self));
  }
  const valid = patch => validateSettings({ ...plain, ...patch }, self);
  assert.deepEqual(DNS_STRATEGIES, ['auto', 'prefer_ipv6', 'prefer_ipv4', 'ipv4_only', 'ipv6_only']);
  assert.deepEqual(RULE_UPDATE_INTERVALS, [0, 24, 120, 168, 720]);
  for (const ruleUpdateHours of RULE_UPDATE_INTERVALS) {
    assert.equal(valid({ ruleUpdateHours }), '');
    assert.equal(copySettings({ ...plain, ruleUpdateHours }).ruleUpdateHours, ruleUpdateHours);
  }
  for (const ruleUpdateHours of [null, '24', 24.01, -1, 1, 48, 719, 721, true, NaN, Infinity]) {
    assert.match(valid({ ruleUpdateHours }), /更新周期/);
  }
  for (const fakeDns of [1, 0, null, 'true', {}, []]) assert.match(valid({ fakeDns }), /开关/);
  for (const key of ['dnsStrategy', 'directDnsStrategy']) {
    for (const value of [null, 'AUTO', 'as_is', 'prefer_ipv4 ', 'ipv6', [], {}, 1, true]) {
      assert.match(valid({ [key]: value }), /解析优先级/);
    }
    assert.equal(valid({ [key]: '' }), '');
    assert.equal(copySettings({ ...plain, [key]: '' })[key], 'auto');
  }
  for (const dnsStrategy of DNS_STRATEGIES) {
    for (const directDnsStrategy of DNS_STRATEGIES) {
      const config = { ...plain, fakeDns: true, splitDns: true, dnsStrategy, directDnsStrategy };
      assert.equal(validateSettings(config, self), '');
      assert.deepEqual(copySettings(config), config);
      assert.equal(validateSettings({ ...config, ipv6: false, splitDns: false }, self), '');
    }
  }

  // Exercise the actual ArkUI form's initialization and save actions. Stop at
  // the first builder, before the declarative layout needs a native window.
  const editor = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/settings/DnsEditor.ets'), 'utf8');
  const actions = editor.slice(0, editor.indexOf('  @Builder')).replace('@Component', '')
    .replace('export struct', 'export class').replace(/@(State|Prop) /g, '') + '\n}';
  const js = ts.transpileModule(actions, {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText;
  const mod = {};
  new Function('exports', 'require', 'Curve', js)(mod, name => name === './SettingsStore' ? store : {}, {EaseOut: 1});
  const open = config => {
    const form = new mod.HdyDnsEditor();
    form.config = config;
    form.getUIContext = () => ({ animateTo(_animation, update) { update(); } });
    form.onCommit = value => { form.saved = value; };
    form.aboutToAppear();
    return form;
  };
  const presets = open(provided);
  assert.equal(presets.selected(false), store.REMOTE_DNS.indexOf('tcp://8.8.8.8'));
  assert.equal(presets.selected(true), 0);
  presets.pick(false, 0);
  assert.equal(presets.address(false), 'local');
  presets.pick(true, store.DIRECT_DNS.indexOf('udp://1.1.1.1') + 1);
  assert.equal(presets.address(true), 'udp://1.1.1.1');
  assert.equal(presets.regional, false);
  presets.pick(true, 0);
  assert.equal(presets.regional, true);
  assert.equal(presets.address(true), 'alidns');
  presets.pick(false, store.REMOTE_DNS.length + store.DNS_KEYS.length);
  assert.ok(presets.custom(false));
  presets.update(false, 'tcp://[2001:db8::1]:5335');
  presets.fallback = false;
  presets.commit();
  assert.equal(presets.saved.dns, 'tcp://[2001:db8::1]:5335');
  assert.equal(presets.saved.dnsFallback, false);
  const old = open(legacy);
  old.commit();
  assert.deepEqual(old.saved, legacy);
  const form = open(plain);
  assert.equal(form.fake, false);
  form.selectStrategy(false, 1);
  form.selectStrategy(false, -1);
  form.selectStrategy(true, 3);
  assert.equal(form.strategy(false), 'prefer_ipv6');
  assert.equal(form.strategy(true), 'auto');
  form.split = true;
  form.fake = true;
  assert.match(form.fakeHint(), /本机.*重连/);
  form.selectStrategy(true, 3);
  form.selectStrategy(true, 99);
  form.update(true, 'http://dns.invalid');
  assert.equal(form.address(false), 'cloudflare');
  assert.equal(form.address(true), 'http://dns.invalid');
  form.commit();
  assert.equal(form.saved, undefined);
  assert.match(form.error, /HTTPS/);
  form.update(true, ' https://dns.invalid/query ');
  form.commit();
  assert.deepEqual(form.saved, { ...plain, splitDns: true, fakeDns: true, dnsStrategy: 'prefer_ipv6',
    directDnsStrategy: 'ipv4_only', directDns: 'https://dns.invalid/query' });
  assert.deepEqual(plain, { ...defaultSettings(), ipv6: true, ipv6Mode:'prefer_ipv4', splitDns:false,
    regionalDns:false, dns:'cloudflare' });
  const disabled = open({ ...form.saved, ipv6: false, ipv6Mode: 'ipv4_only', final: 'direct' });
  assert.match(disabled.fakeHint(), /默认出站为代理/);
  disabled.selectStrategy(false, 0);
  disabled.selectStrategy(true, 1);
  disabled.split = false;
  disabled.commit();
  assert.deepEqual(disabled.saved, { ...form.saved, ipv6: false, ipv6Mode: 'ipv4_only', final: 'direct', splitDns: false });
  const restored = open({ ...disabled.saved, ipv6: true, ipv6Mode:'prefer_ipv4', splitDns: true });
  restored.fake = false;
  restored.commit();
  assert.deepEqual(restored.saved, { ...form.saved, final: 'direct', fakeDns: false });
  console.log('PASS independent DNS strategy pairs, Fake DNS, IPv6 and split preference retention, rule intervals');
}

function testRegionPicker() {
  const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/settings/AutoRegionPicker.ets'), 'utf8');
  const logic = source.slice(0, source.indexOf('  @Builder'))
    .replace('@Component', '').replace('export struct', 'export class').replace(/@(State|Prop) /g, '') + '\n}';
  const js = ts.transpileModule(logic, {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText;
  const mod = {};
  class Scroller { scrollToIndex(index) { assert.equal(index, 0); } }
  new Function('exports', 'require', 'Scroller', js)(mod, id => id === './AutoRegions' ? regions : {}, Scroller);
  const initial = ['HK'];
  const open = () => {
    const form = Object.assign(new mod.HdyAutoRegionPicker(), {
      english:true, initial, nodes:['🇯🇵 Tokyo','DE Berlin'], flags:[], excluded:[1]
    });
    form.aboutToAppear();
    return form;
  };
  const form = open();
  assert.equal(form.rows.getData(0).code, 'JP');
  form.search('Berlin');
  assert.equal(form.rows.totalCount(), 1);
  assert.equal(form.rows.getData(0).count, 0, 'a filtered region can still be preselected');
  form.toggle('DE');
  form.search('nothing matches this');
  assert.equal(form.empty, true);
  form.search('日本');
  assert.equal(form.empty, false);
  form.toggle('JP');
  form.toggle('HK');
  assert.deepEqual(form.selected, ['DE','JP']);
  assert.deepEqual(initial, ['HK']);
  assert.deepEqual(open().selected, initial, 'closing the sheet without Done leaves the draft unchanged');
  // Exercise the same handlers used by the two header buttons.
  const actions = [...source.matchAll(/\.onClick\(\(\): void => (.*)\)$/gm)].map(match => match[1]);
  const clear = actions.find(action => action.includes('this.selected = []'));
  const done = actions.find(action => action.includes('this.onDone('));
  assert.ok(clear && done);
  form.onDone = value => { form.saved = value; };
  new Function(done).call(form);
  assert.deepEqual(form.saved, ['DE','JP']);
  assert.notEqual(form.saved, form.selected);
  new Function(clear).call(form);
  assert.deepEqual(form.selected, []);
  assert.deepEqual(initial, ['HK']);
  assert.deepEqual(form.saved, ['DE','JP']);
  console.log('PASS region picker search, preselection, draft isolation, clear and Done');
}

function testAutoEditor(store) {
  const { AUTO_MODES, BALANCER_STRATEGIES, defaultSettings, validateSettings,
    autoModeLabel, transferBudget, copySettings, needsTransferConsent } = store;
  const plain = defaultSettings();
  assert.equal(plain.toleranceMs, 30);
  assert.equal(copySettings({ ...plain, toleranceMs: 50 }).toleranceMs, 50);
  assert.equal(copySettings({ ...plain, toleranceMs: 0 }).toleranceMs, 0);
  const valid = patch => validateSettings({ ...plain, ...patch }, self);
  assert.deepEqual(AUTO_MODES, ['lowest', 'stable', 'spread', 'first-alive',
    'gaming', 'streaming', 'speed', 'first']);
  assert.deepEqual(BALANCER_STRATEGIES, ['', 'pool', 'round-robin', 'consistent-hashing',
    'sticky-sessions', 'lowest-delay']);
  assert.equal(valid({ autoMode: 'balance' }), '');
  assert.equal(valid({autoRegions: ['JP', 'HK'], preferSameRegion: true}), '');
  for (const autoRegions of [null, true, 'JP', ['jp'], ['JP', 'JP'], ['JP', 'XX'], [''], [1], ['🇯🇵']]) {
    assert.match(valid({ autoRegions }), /地区/);
  }
  for (const preferSameRegion of [null, 'false', 0]) {
    assert.match(valid({preferSameRegion}), /地区/);
  }
  const limited = {...plain, autoRegions:['JP','DE'], preferSameRegion:true};
  const runtime = store.effectiveSettings(limited);
  assert.deepEqual(runtime.autoRegions, limited.autoRegions);
  assert.equal(runtime.preferSameRegion, true);
  runtime.autoRegions.pop();
  assert.deepEqual(limited.autoRegions, ['JP','DE']);
  const names = ['🇯🇵 Tokyo', '香港 → 日本', '德国', 'Unknown'];
  const flags = [{index: 0, server: 'GB', exit: 'de'}, {index: 3, server:'US', exit:''}];
  const choices = regions.regionChoices(names, flags, ['GB'], false);
  assert.equal(choices.length, 249);
  assert.deepEqual(choices.slice(0, 3).map(row => [row.code, row.count]), [['DE', 2], ['JP', 1], ['GB', 0]]);
  for (const term of ['日本', ' jp ', 'Tokyo', '🇯🇵', 'Japan']) {
    assert.deepEqual(regions.searchRegions(choices, term).map(row => row.code), ['JP']);
  }
  assert.equal(regions.matchesAutoRegions(names.slice(0,1), flags, ['JP']), false);
  assert.equal(regions.matchesAutoRegions(names, flags, ['GB','US']), false);
  assert.equal(regions.matchesAutoRegions(names, flags, ['SG','DE']), true);
  assert.equal(regions.matchesAutoRegions(names, flags, ['DE'], [0,2]), false);
  const filtered = regions.regionChoices(names, flags, [], true, [0,2]);
  assert.equal(filtered[0].code, 'JP');
  assert.equal(filtered[1].count, 0);
  assert.deepEqual(regions.searchRegions(choices, 'us').map(row => row.code), ['US']);
  assert.equal(regions.matchesAutoRegions([], [], []), true);
  assert.equal(regions.regionSummary(['JP'], true), 'Japan');
  assert.equal(regions.regionSummary(['JP','DE','FR'], false), '日本、德国等 3 个地区');
  assert.equal(regions.regionSummary([], false), '不限地区');
  assert.equal(copySettings({ ...plain, autoMode: 'balance' }).autoMode, 'spread');
  assert.equal(autoModeLabel({ ...plain, autoMode: 'balance' }), autoModeLabel({ ...plain, autoMode: 'spread' }));
  assert.equal(new Set(AUTO_MODES.map(autoMode => autoModeLabel({ ...plain, autoMode }))).size, AUTO_MODES.length);
  for (const patch of [{ autoMode: 'FIRST' }, { autoMode: null }, { autoMode: '' }, { autoMode: '__proto__' },
    { balancerStrategy: null }, { balancerStrategy: 'unsupported' }, { balancerStrategy: 'first-alive' },
    { balancerStrategy: ['pool'] }, { intervalCustom: null }, { intervalCustom: 'false' }]) {
    assert.ok(valid(patch), JSON.stringify(patch));
  }

  const editor = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/settings/NetworkEditors.ets'), 'utf8');
  const start = editor.indexOf('export struct HdyAutoEditor');
  assert.ok(start > 0);
  const actions = editor.slice(0, editor.indexOf('const SIZES')) +
    editor.slice(start, editor.indexOf('  @Builder', start)).replace('export struct', 'export class')
      .replace(/@(State|Prop) /g, '') + '\n}';
  const js = ts.transpileModule(actions, {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText;
  const mod = {};
  new Function('exports', 'require', js)(mod, name => name === './SettingsStore' ? store :
    name === './AutoRegions' ? regions : {});
  const open = (config = plain, connected = true) => {
    const form = new mod.HdyAutoEditor();
    Object.assign(form, { config, connected, hasProfile: true, selfBundle: self,
      getUIContext: () => ({ showAlertDialog: options => { form.dialog = options; } }),
      onCommit: data => { form.saved = data; }
    });
    form.aboutToAppear();
    return form;
  };
  const constrained = open(limited);
  constrained.nodes = ['🇩🇪 Berlin'];
  constrained.regions = ['JP'];
  constrained.commit();
  assert.match(constrained.errorText, /没有符合地区限制/);
  assert.equal(constrained.saved, undefined);
  constrained.manual = true;
  constrained.commit();
  assert.equal(constrained.changingMode(), false);
  assert.deepEqual(constrained.saved.autoRegions, ['JP']);
  assert.match(constrained.saveHint(), /手选/);
  constrained.saved = undefined;
  constrained.chooseMode('first');
  constrained.commit();
  assert.equal(constrained.saved, undefined, 'changing mode returns to automatic selection, recheck regions');
  constrained.hasProfile = false;
  constrained.commit();
  assert.deepEqual(constrained.saved.autoRegions, ['JP']);
  assert.equal(constrained.saved.preferSameRegion, true);
  assert.deepEqual(limited.autoRegions, ['JP','DE']);
  console.log('PASS automatic region names, search, measured exits, constraints and manual selection');
  for (const key of AUTO_MODES) {
    const form = open();
    form.chooseMode(key);
    assert.equal(form.mode, key);
    const next = form.draft();
    assert.equal(next.autoMode, key);
    assert.equal(next.intervalSec, key === 'gaming' ? 60 : 600);
    assert.equal(next.intervalCustom, false);
    assert.equal(validateSettings(next, self), '');
    assert.equal(form.changingMode(), key !== 'lowest');
    assert.match(form.saveHint(), key === 'lowest' ? /应用到当前连接/ : /自动选择.*重新连接/);
  }
  for (const strategy of BALANCER_STRATEGIES) {
    const form = open({ ...plain, autoMode: 'balance' }, false);
    form.strategy = strategy;
    form.commit();
    assert.equal(form.saved.autoMode, 'spread');
    assert.equal(form.saved.balancerStrategy, strategy);
    assert.equal(form.changingMode(), strategy !== '');
    assert.doesNotMatch(form.saveHint(), /重新连接/);
    assert.equal(autoModeLabel(form.saved), strategy ? store.BALANCER_LABELS[strategy] : '负载均衡');
    form.chooseMode('stable');
    assert.equal(form.draft().balancerStrategy, '');
    form.chooseMode('spread');
    assert.equal(form.draft().balancerStrategy, strategy);
  }
  const defaults = open();
  const noProfile = open(plain, false);
  noProfile.hasProfile = false;
  noProfile.chooseMode('stable');
  assert.equal(noProfile.saveHint(), '');
  const provider = open({ ...plain, chainMode: 'psiphon', chainStatus: 'extra_security', chainConsent: 'psiphon' });
  provider.chooseMode('speed');
  assert.match(provider.saveHint(), /自动选择/);
  provider.commit();
  assert.ok(provider.dialog || provider.saved?.autoMode === 'speed');
  provider.chooseMode('lowest');
  provider.commit();
  assert.equal(provider.saved.autoMode, 'lowest');
  defaults.setIntervalText('600', true);
  assert.equal(defaults.custom, false, 'initial TextInput echo is not a manual interval');
  defaults.chooseMode('gaming');
  assert.equal(defaults.interval, '60');
  defaults.setIntervalText('60', true);
  defaults.chooseMode('streaming');
  assert.equal(defaults.interval, '600');
  defaults.setIntervalText('60', true);
  defaults.setIntervalText('600', true);
  defaults.chooseMode('gaming');
  assert.equal(defaults.interval, '600', 'explicit default interval must not be overwritten');
  defaults.commit();
  const restored = open(defaults.saved);
  assert.equal(restored.custom, true);
  restored.setIntervalText('', false);
  assert.equal(restored.interval, '60');
  restored.setIntervalText('60', true);
  restored.chooseMode('speed');
  assert.equal(restored.interval, '600');
  for (const invalid of ['29', '86401', '1e3', '42.5', '']) {
    restored.setIntervalText(invalid, true);
    restored.commit();
    assert.ok(restored.errorText);
    assert.equal(restored.saved, undefined);
    assert.equal(restored.dialog, undefined);
  }
  restored.setIntervalText('120', true);
  restored.commit();
  assert.equal(restored.saved, undefined);
  assert.match(restored.dialog.message, /7 个节点.*512 KiB.*3\.5 MiB.*120 秒.*移动数据.*重新连接/);
  restored.dialog.primaryButton.action();
  assert.equal(restored.saved, undefined);
  restored.dialog.secondaryButton.action();
  assert.equal(restored.saved.autoMode, 'speed');
  assert.equal(restored.saved.intervalSec, 120);
  assert.equal(restored.saved.intervalCustom, true);
  const probe = { ...plain, transferCheck: true, uploadBytes: 131072, downloadBytes: 131072 };
  for (const autoMode of AUTO_MODES) {
    const config = { ...probe, autoMode };
    const bytes = autoMode === 'first' ? 0 : (autoMode === 'speed' ? 7 * 640 * 1024 : 5 * 256 * 1024);
    assert.equal(transferBudget(config), bytes);
  }
  const faster = open(probe);
  faster.chooseMode('gaming');
  faster.commit();
  assert.match(faster.dialog.message, /1\.25 MiB.*60 秒/);
  const fixed = open(probe);
  fixed.chooseMode('first');
  fixed.commit();
  assert.equal(fixed.dialog, undefined);
  assert.equal(fixed.saved.autoMode, 'first');
  assert.equal(needsTransferConsent(fixed.saved, probe), true);
  assert.deepEqual(plain, defaultSettings());
  console.log('PASS auto goals, spread strategies, default and explicit intervals, fixed first and transfer consent');
}

function testNetworkOptions(store) {
  const { defaultSettings, validateSettings, validateChainSelection, transferBudget, needsTransferConsent } = store;
  const plain = defaultSettings();
  for (const [field, expected] of Object.entries(addedFields)) assert.deepEqual(plain[field], expected, field);
  const validate = patch => validateSettings({ ...plain, ...patch }, self);
  for (const patch of [
    { autoMode: 'fast' }, { uploadBytes: -1 }, { downloadBytes: 1536 }, { uploadBytes: 262144 },
    { uploadBytes: '1024' }, { transferCheck: 'yes' }, { transferCheck: null },
    { chainStatus: 'both' }, { chainStatus: 'extra_security' }, { chainProfileId: 3 },
    { chainStatus: 'unblocker', chainNode: '#hdy-auto#', chainProfileId: 'other' },
    { chainStatus: 'unblocker', chainNode: 'a', chainProfileId: ' ' },
    { tlsFragment: '1' }, { tlsPadding: 1 }, { tlsMixedSniCase: 'false' }, { tlsFragmentPackets: '1-6' },
    { tlsFragmentSize: '0' }, { tlsFragmentSize: '20-10' }, { tlsFragmentSize: '1-1501' },
    { tlsFragmentSleep: '1-' }, { tlsFragmentSleep: '0-501' }, { tlsFragmentSleep: '-1' },
    { tlsPaddingSize: null }, { tlsPaddingSize: '5-7-10' }, { tlsPaddingSize: '0-20' }
  ]) assert.ok(validate(patch), JSON.stringify(patch));
  for (const tlsFragmentPackets of ['tlshello', '1-1', '1-2', '1-3', '1-4', '1-5']) {
    assert.equal(validate({ tlsFragment: true, tlsFragmentPackets, tlsFragmentSleep: '0-500',
      tlsFragmentSize: '1500', tlsMixedSniCase: true, tlsPadding: true, tlsPaddingSize: '1-1500' }), '');
  }
  assert.equal(validate({ tlsFragmentSleep: '0', tlsFragmentSize: '1', tlsPaddingSize: '1500' }), '');
  for (const size of [0, 1, 2, 4, 8, 16, 32, 64, 128]) {
    assert.equal(validate({ transferCheck: true, uploadBytes: size * 1024, downloadBytes: size * 1024 }), '');
  }
  const speed = { ...plain, autoMode: 'speed' };
  const both = { ...plain, transferCheck: true, uploadBytes: 131072, downloadBytes: 131072 };
  const speedAndUpload = { ...both, autoMode: 'speed' };
  assert.equal(transferBudget(plain), 0);
  assert.equal(transferBudget({ ...both, transferCheck: false }), 0);
  assert.equal(transferBudget(speed), 7 * 512 * 1024);
  assert.equal(transferBudget(both), 5 * 256 * 1024);
  assert.equal(transferBudget(speedAndUpload), 7 * 640 * 1024);
  assert.equal(needsTransferConsent(plain, speed), true);
  assert.equal(needsTransferConsent(plain, both), true);
  assert.equal(needsTransferConsent(speed, speedAndUpload), true);
  assert.equal(needsTransferConsent(speed, { ...speed, intervalSec: 30 }), true);
  assert.equal(needsTransferConsent(speedAndUpload, speed), false);
  assert.equal(needsTransferConsent(speed, plain), false);
  assert.equal(needsTransferConsent(plain, { ...plain, intervalSec: 30 }), false);
  assert.equal(needsTransferConsent(both, both), false);
  for (const chainStatus of ['unblocker', 'extra_security']) {
    const same = { ...plain, chainStatus, chainProfileId: 'one', chainNode: 'b' };
    const group = { ...same, chainNode: '#hdy-auto#', chainGroup: true };
    assert.equal(validate(group), '');
    assert.equal(validateChainSelection(group, 'two', '#hdy-auto#', ['a', 'b']), '');
    assert.ok(validateChainSelection(group, 'one', '#hdy-auto#', ['a', 'b']));
    assert.ok(validateChainSelection(group, 'two', 'a', []));
    assert.ok(validateChainSelection({...group,chainNode:'gone'}, 'two', 'a', ['a','b']));
    assert.ok(validate({...group,chainGroup:'true'}));
    assert.ok(validate({...group,chainStatus:'off'}));
    assert.equal(validate(same), '');
    assert.equal(validateChainSelection(same, 'one', 'a', ['a', 'b']), '');
    assert.equal(validateChainSelection(same, 'one', '#hdy-auto#', ['a', 'b']), '');
    assert.ok(validateChainSelection(same, 'one', '#hdy-auto#', ['b']));
    assert.ok(validateChainSelection(same, 'one', 'b', ['a', 'b']));
    assert.ok(validateChainSelection(same, 'one', 'a', ['a', 'c']));
    assert.equal(validateChainSelection(same, 'two', 'b', ['b']), '');
  }
  assert.equal(validateChainSelection(plain, '', '', []), '');
}

function testProviders(store) {
  const { defaultSettings, validateSettings, validateChainSelection, chainProvider } = store;
  const plain = defaultSettings();
  const { providerJson, providerFromJson, providerRuntime, providerIssue } = provider;
  const hops = providerFromJson({
    unblocker: {
      mode: 'warp_auto',
      warp: { 'license-key': 'LOCAL_LICENSE', endpoint: 'scan', mtu: 1300, 'noise-size': '3-9',
        scanner: { 'search-noise': false, count: 4, ports: [2408] },
        masque: { vhttp: 'h3', 'use-ipv6': true, 'ech-enabled': false, 'ech-config': 'unused' },
        awg: { jc: 5, jmin: 4, jmax: 12 } },
      psiphon: { region: 'AUTO', 'protocol-mode': 'inproxy', 'beast-mode': true,
        'conduit-pairing-id': 'SAMPLE_CONDUIT', 'osl-root-url': 'https://lists.invalid/osl/' }
    },
    'extra-security.warp.license-key': 'OTHER_LICENSE',
    'extra-security.psiphon.protocol-mode': 'cdn', 'psiphon-keep-server': true
  });
  const active = providerRuntime(hops, 'unblocker', 'warp_auto');
  assert.equal(active.warp['license-key'], 'LOCAL_LICENSE');
  assert.deepEqual(active.warp.scanner, { 'search-noise': false, count: 4, ports: [2408] });
  assert.deepEqual(active.warp.masque, { vhttp: 'h3', 'use-ipv6': true, 'ech-enabled': false });
  assert.deepEqual(active.warp.awg, { jc: 5, jmin: 4, jmax: 12 });
  assert.equal(active.warp['noise-size'], '3-9');
  assert.doesNotMatch(JSON.stringify(active), /SAMPLE_CONDUIT|OTHER_LICENSE|unused|lists.invalid/);
  const exit = providerRuntime(hops, 'extra_security', 'warp');
  assert.deepEqual(exit.warp, { 'license-key': 'OTHER_LICENSE', endpoint: 'profile' });
  assert.deepEqual(providerRuntime(hops, 'extra_security', 'psiphon').psiphon, { 'protocol-mode': 'cdn' });
  assert.equal(providerRuntime(hops, 'unblocker', 'psiphon').psiphon['conduit-pairing-id'], 'SAMPLE_CONDUIT');
  assert.deepEqual(providerJson(hops, true), {});
  assert.deepEqual(providerFromJson(providerJson(hops, false)), hops);
  for (const [stored, core] of Object.entries({ auto:'warp_auto', wireguard:'warp', amneziaWg:'warp_awg', masque:'warp_masque' })) {
    const imported = providerFromJson({ 'unblocker.warp.tunnel': stored, 'unblocker.psiphon.region': 'unitedStates' });
    assert.equal(imported.unblocker.tunnel, core);
    assert.equal(imported.unblocker.region, 'US');
    assert.equal(providerJson(imported, false).unblocker.warp.tunnel, stored);
  }
  const modified = providerFromJson({ 'unblocker.psiphon.protocol-mode': 'direct' }, hops);
  assert.equal(modified.unblocker['protocol-mode'], 'direct');
  assert.equal(hops.unblocker['protocol-mode'], 'inproxy');
  assert.equal(providerRuntime(modified, 'unblocker', 'psiphon').psiphon['conduit-pairing-id'], undefined);
  const copy = store.copySettings({ ...plain, providerHops: hops });
  copy.providerHops.unblocker['license-key'] = '';
  assert.equal(hops.unblocker['license-key'], 'LOCAL_LICENSE');
  for (const invalid of [
    { 'unblocker.warp.scanner': { count: 100000 } },
    { 'unblocker.psiphon.osl-root-url': 'http://test.invalid/' },
    { 'unblocker.psiphon.osl-root-url': 'https://user:pwd@test.invalid/' },
    { 'extra-security.psiphon.protocol-mode': 'inproxy' },
    { 'unblocker.warp.noise': '4-1' },
    { 'unblocker.warp.mtu': 1 },
    { 'unblocker.warp.masque.vhttp': 'h4' },
    { 'unblocker.warp.masque.ech-enabled': 'false' }
  ]) {
    assert.throws(() => providerFromJson(invalid));
  }
  const custom = providerFromJson({ 'unblocker.warp.endpoint': 'custom' });
  assert.ok(providerIssue(custom, 'unblocker', 'warp'));
  assert.equal(providerIssue(custom, 'unblocker', 'warp_masque'), '');
  // Exercise the real quick row and editor, omitting only ArkUI rendering.
  const loadComponent = (name, marker, config, direction) => {
    const file = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/settings', name + '.ets'), 'utf8');
    const code = file.slice(0, file.indexOf(marker)).replace('@Component', '')
      .replace('export struct', 'export class').replace(/@(Prop|State|Link) /g, '') + '\n}';
    const mod = {};
    const imports = { './ProviderOptions': provider, './SettingsStore': store,
      '../components/Material': { nodeMaterial: () => undefined }, '../profiles/ProfileStore': { AUTO_NODE: '#hdy-auto#' } };
    new Function('exports', 'require', ts.transpileModule(code, {
      compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
    }).outputText)(mod, key => imports[key] ?? {});
    const instance = new mod['Hdy' + name]();
    return Object.assign(instance, { config, chainSide: direction, initialDirection: direction, profiles: [
      { id: 'main', selected: 'a', nodes: ['a', 'b'] }, { id: 'second', selected: 'c', nodes: ['c'] }
    ], onCommit: data => { instance.saved = data; }, onOpen: () => { instance.opened = true; } });
  };
  const profileChain = { ...plain, chainStatus: 'unblocker', chainMode: 'profile', chainNode: 'c',
    chainProfileId: 'second', chainGroup: true };
  const quick = loadComponent('ChainQuick', '  build()', profileChain, 'unblocker');
  quick.toggle();
  assert.equal(quick.saved.chainStatus, 'off');
  assert.equal(quick.saved.chainGroup, undefined);
  quick.config = quick.saved;
  quick.toggle();
  assert.equal(quick.saved.chainStatus, 'unblocker');
  assert.equal(quick.saved.chainGroup, true);
  quick.profiles.pop();
  quick.toggle();
  assert.equal(quick.opened, true);
  const serviceQuick = loadComponent('ChainQuick', '  build()', { ...plain, chainStatus: 'unblocker',
    chainMode: 'psiphon', chainConsent: 'psiphon', providerHops: hops }, 'unblocker');
  serviceQuick.toggle();
  assert.equal(serviceQuick.saved.chainConsent, '');
  assert.deepEqual(serviceQuick.saved.providerHops, hops);
  serviceQuick.config = serviceQuick.saved;
  serviceQuick.toggle();
  assert.equal(serviceQuick.opened, true);
  const edit = loadComponent('ChainEditor', '  @Builder', serviceQuick.config, 'extra_security');
  const fresh = loadComponent('ChainEditor', '  @Builder', plain, 'unblocker');
  fresh.initialMethod = 'warp';
  fresh.aboutToAppear();
  assert.equal(fresh.hops.unblocker.endpoint, 'scan');
  assert.equal(fresh.canCommit(), false);
  const legacy = loadComponent('ChainEditor', '  @Builder', { ...plain, chainStatus: 'unblocker',
    chainMode: 'warp_auto', chainConsent: 'warp' }, 'unblocker');
  legacy.aboutToAppear();
  assert.equal(legacy.hops.unblocker.endpoint, 'profile');
  edit.initialMethod = 'warp';
  edit.aboutToAppear();
  assert.equal(edit.method, 'warp_auto');
  assert.equal(edit.mode, 'extra_security');
  assert.equal(edit.canCommit(), false);
  edit.consent = 'warp';
  edit.chooseMode('unblocker');
  assert.equal(edit.canCommit(), false);
  edit.chooseMethod('psiphon');
  edit.consent = 'psiphon';
  edit.region = 'DE';
  edit.commit();
  assert.equal(edit.saved.psiphonRegion, 'DE');
  assert.equal(edit.saved.providerHops.unblocker.region, 'DE');
  assert.equal(hops.unblocker.region, '');
  assert.equal(chainProvider('profile'), '');
  const main = 'main';
  const auto = '#hdy-auto#';
  for (const chainMode of ['warp_auto', 'warp', 'warp_awg', 'warp_masque', 'psiphon']) {
    const chainConsent = chainMode === 'psiphon' ? 'psiphon' : 'warp';
    const wrong = chainConsent === 'warp' ? 'psiphon' : 'warp';
    assert.equal(chainProvider(chainMode), chainConsent);
    const front = { ...plain, chainMode, chainStatus: 'unblocker', chainConsent };
    const exit = { ...front, chainStatus: 'extra_security' };
    for (const choice of [front, exit]) {
      assert.equal(validateSettings(choice, self), '');
      assert.equal(validateChainSelection(choice, main, 'fixed', []), '');
      assert.ok(validateChainSelection(choice, '', 'fixed', []));
      assert.ok(validateChainSelection(choice, main, '', []));
      for (const bad of [undefined, '', null, false, 'unknown', wrong]) {
        const denied = { ...choice, chainConsent: bad };
        assert.ok(validateSettings(denied, self));
        assert.ok(validateChainSelection(denied, main, 'fixed', []));
      }
      assert.ok(validateSettings({ ...choice, chainProfileId: 'stale' }, self));
      assert.ok(validateSettings({ ...choice, chainNode: 'stale' }, self));
      assert.ok(validateSettings({ ...choice, chainStatus: 'off' }, self));
      assert.ok(validateSettings({ ...choice, chainMode: 'profile', chainProfileId: 'pair', chainNode: 'b' }, self));
    }
    assert.equal(validateChainSelection(front, main, auto, []), '');
    assert.equal(validateChainSelection(exit, main, auto, []), '');
  }
  const psiphon = { ...plain, chainMode: 'psiphon', chainStatus: 'unblocker', chainConsent: 'psiphon' };
  for (const psiphonRegion of ['', 'AT', 'US', 'JP']) {
    assert.equal(validateSettings({ ...psiphon, psiphonRegion }, self), '');
  }
  for (const psiphonRegion of ['jp', 'Us', 'USA', ' US', 'JJ\n', 'A0', 'AUTO', null, 2]) {
    assert.ok(validateSettings({ ...psiphon, psiphonRegion }, self));
  }
  for (const chainMode of ['warp_other', 'WARP', 'other', '', null]) {
    assert.ok(validateSettings({ ...psiphon, chainMode }, self));
  }
  assert.ok(validateSettings({ ...plain, chainConsent: 'warp' }, self));
}

async function testStorage(state) {
  const separate = fixture();
  const failed = separate.process();
  separate.locked = true;
  await assert.rejects(failed.loadSettings(context), { message: failed.SETTINGS_UNAVAILABLE });
  assert.equal(separate.secondary, undefined);
  await assert.rejects(failed.startSeparateStores(context));
  assert.equal(separate.secondary, undefined);
  separate.locked = false;
  await failed.startSeparateStores(context);
  assert.ok(separate.flushed);
  separate.locked = false;
  await failed.loadSettings(context);
  assert.deepEqual(separate.opens, ['settings.db', 'secondary-settings.db', 'secondary-settings.db',
    'secondary-profiles.db', 'secondary-rule-library.db', 'secondary-routing-apps.db', 'secondary-settings.db'].map(name =>
    ({ name, securityLevel: 3, encrypt: true })));
  const secondProcess = separate.process();
  for (const name of ['profiles.db', 'settings.db', 'routing-apps.db', 'rule-library.db']) {
    assert.equal(await secondProcess.databaseName(context, name), 'secondary-' + name);
  }
  await assert.rejects(failed.startSeparateStores(context));
  const original = ['settings.db', 'profiles.db', 'rule-library.db', 'routing-apps.db'];
  for (const name of original) separate.files.add('/data/test/rdb/' + name);
  await assert.rejects(secondProcess.removeOldStores(context)); // no verified connection to the new store
  assert.equal(await failed.hasOldStores(context), true);
  separate.secondary = false;
  await assert.rejects(failed.removeOldStores(context));
  separate.secondary = true;
  const live = '/data/test/rdb/secondary-profiles.db';
  separate.files.delete(live);
  await assert.rejects(failed.removeOldStores(context));
  separate.files.add(live);
  assert.deepEqual(separate.deleted, []);
  separate.rejectDelete = 'profiles.db';
  await assert.rejects(failed.removeOldStores(context));
  assert.deepEqual(separate.deleted, ['settings.db']);
  separate.rejectDelete = '';
  await failed.removeOldStores(context);
  assert.deepEqual(separate.deleted, original);
  assert.equal(await failed.hasOldStores(context), false);
  await assert.rejects(failed.removeOldStores(context));
  assert.deepEqual([...separate.files].sort(), original.map(name => '/data/test/rdb/secondary-' + name).sort());
  assert.equal(await separate.process().databaseName(context, 'profiles.db'), 'secondary-profiles.db');
  separate.db.close();
  const ui = state.process(), extension = state.process();
  state.locked = true;
  await assert.rejects(ui.loadSettings(context), { message: '无法打开设置库，请解锁设备后重试' });
  state.locked = false;
  let newInstall = false;
  const [first, second] = await Promise.all([
    ui.loadSettings(context, () => { newInstall = true; }), ui.loadSettings(context)
  ]);
  assert.equal(newInstall, true);
  assert.deepEqual(first, ui.defaultSettings());
  assert.equal(state.opens.length, 2);
  assert.deepEqual(state.opens[1], { name: 'settings.db', securityLevel: 3, encrypt: true });
  const a = { ...ui.newRule(), name: "One's rule", domains: ['a.example.test'], outbound: 'direct' };
  const b = { ...ui.newRule(), name: '二', ports: ['443'], outbound: 'block' };
  first.rules.push(a, b);
  first.ruleSets = [{ file: 'custom-test.srs', enabled: true, outbound: 'direct', name: 'Test',
    url: 'https://rules.invalid/set.srs', updatedAt: 1750000 }];
  first.splitDns = true;
  first.fakeDns = true;
  first.dnsStrategy = 'prefer_ipv6';
  first.directDnsStrategy = 'ipv4_only';
  first.ruleUpdateHours = 0;
  first.cnDirect = true;
  first.blockAds = true;
  first.directDns = 'https://example.test/dns-query';
  first.notify = true;
  first.haptics = true;
  first.userAgent = 'Example/1.0';
  Object.assign(first, {
    killSwitch: true, killSwitchAllowLan: false, killSwitchCustomRouting: true,
    killSwitchHold: false, killSwitchInQuickSettings: true,
    autoMode: 'speed', autoRegions: ['DE','JP'], preferSameRegion: true,
    transferCheck: true, uploadBytes: 8192, downloadBytes: 4096,
    chainStatus: 'unblocker', chainProfileId: 'one', chainNode: 'b', tlsFragment: true,
    tlsFragmentPackets: '1-3', tlsFragmentSize: '3-12', tlsFragmentSleep: '0',
    tlsMixedSniCase: true, tlsPadding: true, tlsPaddingSize: '128'
  });
  first.apps = ['org.example.app'];
  first.appMode = 'include';
  assert.deepEqual(second, ui.defaultSettings());
  const duringConnect = { ...first, bestIndex: 2 };
  await ui.saveSettings(context, duringConnect);
  assert.equal(duringConnect.bestIndex, 2);
  assert.deepEqual(await extension.loadSettings(context, () => assert.fail('saved settings must skip onboarding')), first);
  const updated = ui.copySettings(first);
  updated.rules.reverse();
  updated.rules[1].enabled = false;
  updated.apps = [];
  updated.appMode = 'all';
  assert.equal(first.rules[0].enabled, true);
  await ui.saveSettings(context, updated);
  assert.deepEqual(await extension.loadSettings(context), updated);
  const packageName = 'org.example.scoped';
  const scoped = {...updated,rules:[{...b,packageNames:[packageName]},a]};
  const conflict = {...scoped,appMode:'exclude',apps:[packageName]};
  await assert.rejects(ui.saveSettings(context, conflict), /VPN.*停用/);
  await assert.rejects(ui.saveSettings(context, {...conflict,appMode:'include',apps:['org.example.other']}), /VPN.*停用/);
  assert.deepEqual(await extension.loadSettings(context),updated);
  state.db.prepare('UPDATE settings SET payload=? WHERE id=1').run(JSON.stringify(conflict));
  const loadedConflict = await ui.loadSettings(context);
  assert.deepEqual(loadedConflict,conflict);
  assert.match(ui.sourcePolicyIssue(loadedConflict),/VPN/);
  await ui.saveSettings(context,{...loadedConflict,appMode:'include'});
  assert.deepEqual((await extension.loadSettings(context)).rules,scoped.rules);
  await ui.saveSettings(context,updated);
  await assert.rejects(ui.saveSettings(context, { ...updated, fakeDns: 'true' }), /开关/);
  await assert.rejects(ui.saveSettings(context, { ...updated, killSwitchHold: 'false' }), /断网保护/);
  await assert.rejects(ui.saveSettings(context, { ...updated, dnsStrategy: 'autO' }), /优先级/);
  await assert.rejects(ui.saveSettings(context, { ...updated, directDnsStrategy: null }), /优先级/);
  await assert.rejects(ui.saveSettings(context, { ...updated, ruleUpdateHours: 48 }), /周期/);
  assert.deepEqual(await extension.loadSettings(context), updated);
  state.db.prepare('UPDATE settings SET payload=?').run(JSON.stringify({
    ...updated, dnsStrategy: '', directDnsStrategy: '', ruleUpdateHours: 720
  }));
  assert.deepEqual(await extension.loadSettings(context), {
    ...updated, dnsStrategy: 'auto', directDnsStrategy: 'auto', ruleUpdateHours: 720
  });
  await ui.saveSettings(context, updated);
  assert.equal(state.opens.length, 3);
  assert.equal(state.db.prepare('SELECT count(*) n FROM settings').get().n, 1);
  await assert.rejects(ui.saveSettings(context, { ...updated, userAgent: 'agent\n' }), /User-Agent/);
  await assert.rejects(ui.saveSettings(context, { ...updated, appMode: 'include', apps: [self] }), /本身/);
  await assert.rejects(ui.saveSettings(context, { ...updated, rules: [ui.newRule()] }), /名称/);
  state.rejectWrites = true;
  await assert.rejects(ui.saveSettings(context, first), { message: '设置未保存，请重试' });
  state.rejectWrites = false;
  assert.deepEqual(await extension.loadSettings(context), updated);
  const beforeRegions = {...updated, cnDirect: false, blockAds: false, splitDns: false, bypassLan: false};
  for (const key of ['routeRegion','ruleOrder','systemDirect']) delete beforeRegions[key];
  state.db.prepare('UPDATE settings SET payload=?').run(JSON.stringify(beforeRegions));
  const afterRegions = await extension.loadSettings(context);
  assert.deepEqual(afterRegions, {...beforeRegions, routeRegion:'cn'});
  assert.deepEqual(extension.routingKeys(afterRegions).slice(-4),
    ['builtin:blockAds','builtin:bypassRegion','builtin:systemDirect','builtin:bypassLan']);
  const legacy = { ...updated };
  delete legacy.haptics;
  delete legacy.userAgent;
  for (const key of Object.keys(addedFields)) delete legacy[key];
  state.db.prepare('UPDATE settings SET payload=?').run(JSON.stringify(legacy));
  assert.deepEqual(await extension.loadSettings(context), { ...legacy, ...addedFields, haptics: false, userAgent: '' });
  state.db.prepare('UPDATE settings SET payload=?').run(JSON.stringify({
    ...legacy, autoMode: 'balance', intervalSec: 300
  }));
  const migrated = await extension.loadSettings(context);
  assert.equal(migrated.autoMode, 'spread');
  assert.equal(migrated.balancerStrategy, '');
  assert.equal(migrated.intervalCustom, true);
  for (const strategy of ui.BALANCER_STRATEGIES) {
    const candidate = { ...migrated, balancerStrategy: strategy };
    await ui.saveSettings(context, candidate);
    assert.deepEqual(await extension.loadSettings(context), candidate);
  }
  const manualGame = { ...updated, autoMode: 'gaming', intervalSec: 60, intervalCustom: true };
  await ui.saveSettings(context, manualGame);
  assert.deepEqual(await extension.loadSettings(context), manualGame);
  await assert.rejects(ui.saveSettings(context, { ...manualGame, balancerStrategy: 'invalid' }), /策略/);
  assert.deepEqual(await extension.loadSettings(context), manualGame);
  const previous = { ...updated };
  delete previous.chainConsent;
  delete previous.chainMode;
  delete previous.psiphonRegion;
  state.db.prepare('UPDATE settings SET payload=?').run(JSON.stringify(previous));
  assert.deepEqual(await extension.loadSettings(context), updated);
  const service = { ...updated, chainMode: 'psiphon', chainConsent: 'psiphon',
    chainProfileId: '', chainNode: '', psiphonRegion: 'SG',
    providerHops: provider.providerFromJson({ 'extra-security.psiphon.protocol-mode': 'cdn' }) };
  await ui.saveSettings(context, service);
  assert.deepEqual(await extension.loadSettings(context), service);
  await assert.rejects(ui.saveSettings(context, { ...service, chainMode: 'warp_auto' }));
  assert.deepEqual(await extension.loadSettings(context), service);
  const missingConsent = { ...service };
  delete missingConsent.chainConsent;
  state.db.prepare('UPDATE settings SET payload=?').run(JSON.stringify(missingConsent));
  await assert.rejects(extension.loadSettings(context));
  for (const payload of ['not json', JSON.stringify({ ...updated, final: 'bad' })]) {
    state.db.prepare('UPDATE settings SET payload=?').run(payload);
    await assert.rejects(extension.loadSettings(context), { message: '读取设置失败，请检查设置或恢复默认值' });
  }
  await ui.saveSettings(context, ui.defaultSettings());
  assert.deepEqual(await extension.loadSettings(context), ui.defaultSettings());
  assert.deepEqual(await ui.loadIdentity(context), { enabled: false, perHost: true, seed: '' });
  const identity = { enabled: true, perHost: true, seed: 'TEST_ONLY_INSTALLATION' };
  await ui.saveSettings(context, updated, identity);
  assert.deepEqual(await extension.loadSettings(context), updated);
  assert.deepEqual(await ui.loadIdentity(context), identity);
  assert.equal(state.db.prepare('SELECT count(*) n FROM settings').get().n, 2);
  assert.doesNotMatch(state.db.prepare('SELECT payload FROM settings WHERE id=1').get().payload, /TEST_ONLY/);
  await ui.saveSettings(context, first);
  assert.deepEqual(await ui.loadIdentity(context), identity);
  for (const seed of ['', 'bad seed', 'id\r\nHeader: injected', 'a'.repeat(257), '标识']) {
    await assert.rejects(ui.saveSettings(context, updated, { ...identity, seed }), /设备标识/);
  }
  state.rejectWrites = true;
  await assert.rejects(ui.saveSettings(context, updated, ui.defaultIdentity()));
  state.rejectWrites = false;
  assert.deepEqual(await extension.loadSettings(context), first);
  assert.deepEqual(await ui.loadIdentity(context), identity);
  state.db.prepare("UPDATE settings SET payload='malformed' WHERE id=2").run();
  await assert.rejects(ui.loadIdentity(context), /无法读取订阅标识/);
  assert.deepEqual(await extension.loadSettings(context), first);
  await ui.saveSettings(context, first, ui.defaultIdentity());
  assert.deepEqual(await ui.loadIdentity(context), ui.defaultIdentity());
  assert.equal(state.cursors, 0);
}

async function testProxyLinks() {
  const code = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/settings/ProxyLinks.ets'), 'utf8');
  const text = ts.transpileModule(code, {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText;
  let seed = '0OI1lAbCd2345abcdefghijk';
  const nets = [{ type: 0, ip: '10.0.0.1' }, { type: 3, ip: '172.19.0.1' }, { type: 1, ip: '192.168.4.3' }];
  const connection = {
    NetBearType: { BEARER_VPN: 3, BEARER_WIFI: 1, BEARER_ETHERNET: 2 },
    getAllNets: async () => nets, getNetCapabilities: async net => ({ bearerTypes: [net.type] }),
    getConnectionProperties: async net => ({ linkAddresses: [{ address: { address: net.ip } }] })
  };
  const api = {};
  new Function('exports', 'require', text)(api, id => id === 'libhiddify.so' ?
    { default: { seed: async () => seed } } : { connection });
  assert.equal(await api.proxyPassword(), 'AbCd-2345');
  seed = '';
  await assert.rejects(api.proxyPassword());
  assert.equal(await api.sharingAddress(), '192.168.4.3');
  nets.pop();
  assert.equal(await api.sharingAddress(), '');
  assert.equal(api.proxyLink('', 12338, 'private'), '');
  assert.equal(api.proxyLink('127.0.0.1', 12334, ''), 'socks://127.0.0.1:12334#Localhost only');
  assert.equal(api.proxyLink('fd00::2', 12338, 'a@b#c'), 'socks://hiddify:a%40b%23c@[fd00::2]:12338#LAN only');
  assert.equal(api.proxyLink('192.168.4.3', 12338, 'a&b?', true),
    'tg://socks?server=192.168.4.3&port=12338&user=hiddify&pass=a%26b%3F');
  console.log('PASS private LAN address, fresh proxy secret and encoded SOCKS/Telegram links');
}

async function main() {
  await testProxyLinks();
  const state = fixture();
  try {
    testValidation(state.process());
    testKillSwitch(state.process());
    testDnsEditor(state.process());
    testRegionPicker();
    testAutoEditor(state.process());
    testNetworkOptions(state.process());
    testProviders(state.process());
    await testStorage(state);
    console.log('Settings tests passed: rules, apps, probes, chain, provider consent, TLS, transfer budget, storage.');
  } finally {
    state.db.close();
  }
}
main().catch(error => { console.error(error); process.exitCode = 1; });
