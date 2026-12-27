// Run after Use-DevEco.ps1. The sources are real, the ArkTS utilities, Go
// regex responses, incoming Wants, downloads and settings writes are fixtures.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const source = name => fs.readFileSync(path.resolve(__dirname, '../entry/src/main/ets', name + '.ets'), 'utf8');
const compile = src => ts.transpileModule(src, {
  compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
}).outputText;
const signals = [], filters = [], patterns = [];
let serial = 0;
const deps = {
  '@kit.ArkTS': {
    url: { URL: { parseURL: input => new URL(input) } },
    util: {
      generateRandomUUID: () => 'id-' + ++serial,
      TextDecoder: { create: () => ({ decodeToString: bytes => new TextDecoder().decode(bytes) }) },
      TextEncoder: { create: () => ({ encodeInto: text => new TextEncoder().encode(text) }) },
      Base64Helper: class {
        encodeToStringSync(bytes) { return Buffer.from(bytes).toString('base64'); }
        decodeSync(text) { return Buffer.from(text, 'base64'); }
      }
    }
  },
  './ProfileFiles': { BAD_LINK: 'invalid' },
  'libhiddify.so': { default: {
    async command(message) {
      const { op, query, sites } = JSON.parse(message);
      assert.equal(op, 'ruleMatches');
      assert.deepEqual(sites, []);
      filters.push(query);
      return JSON.stringify({ code: query === '[' ? -1 : 0 });
    },
    async validateRules(buffer, binary) {
      assert.equal(binary, false);
      const [rule] = JSON.parse(new TextDecoder().decode(buffer)).rules;
      assert.ok(rule.domain_regex.length <= 256);
      patterns.push(...rule.domain_regex);
      return rule.domain_regex.includes('(') ? 0 : 1;
    }
  } }
};
function load(name) {
  const mod = {};
  new Function('exports', 'require', 'AppStorage', compile(source(name)))(mod, key => deps[key] ?? {},
    { setOrCreate: (key, value) => signals.push([key, value]) });
  return mod;
}
const settings = deps['./SettingsStore'] = load('settings/SettingsStore');
const model = deps['./RouteModel'] = load('settings/RouteModel');
const exchange = load('settings/RuleExchange');
const inputs = load('profiles/ProfileInputs');

// Use the original event handlers without ArkUI's declarative build syntax.
function component(name, actions, mocks = {}) {
  const text = source(name);
  const methods = actions.map(key => {
    const match = text.match(new RegExp('^  private (?:async )?' + key + '\\([\\s\\S]*?^  }', 'm'));
    assert.ok(match, key);
    return match[0];
  });
  const mod = {};
  const scope = { ...settings, ...model, ...exchange, $r: key => key, ...mocks };
  new Function('exports', ...Object.keys(scope), compile('export class Actions {\n' + methods.join('\n') + '\n}'))(
    mod, ...Object.values(scope));
  return new mod.Actions();
}

const prefix = 'hiddify:///settings/routing-options?routeRule=';
const file = (...rows) => JSON.stringify({ 1: rows });
const link = json => prefix + Buffer.from(JSON.stringify(json)).toString('base64');
const self = 'org.example.self';
const row = { 1: 0, 2: true, 3: '示例 🚀', 4: 0, 9: 1, 10: ['443', '8000:8100'], 11: ['1024:65535'],
  12: [0, 1, 2, 3, 4, 5], 13: ['203.0.113.0/24'], 14: ['fd00::/8'], 15: ['test.invalid'],
  16: ['.test.invalid'], 17: ['one'], 18: ['^test[0-9]+\\.invalid$'], 19: 'hk|香港' };
const base = settings.defaultSettings();
const preview = text => exchange.previewRoutes(base, text);
const valid = config => assert.equal(settings.validateSettings(config, self), '');

async function checkWant() {
  const uri = link(file(row));
  const profile = 'hiddify://import/https://example.invalid/list';
  for (const address of [uri, profile, uri]) inputs.receiveProfileWant({ uri: address });
  assert.deepEqual(signals, [['hdyIncoming', 1], ['hdyIncoming', 2]]);
  const page = component('pages/Index', ['incoming'], {
    HdyPanel: { Quick: 'quick', Add: 'add' }, HdyCoreState: { Ready: 1 }, consumeIncoming: inputs.consumeIncoming
  });
  Object.assign(page, { active: true, visible: true, coreStatus: 1, incomingSerial: 2, pendingInputs: [],
    sheetVisible: true, showPanel(panel) { this.sheetVisible = true; this.panel = panel; },
    preview(items) { this.received = items; } });
  await page.incoming();
  assert.equal(page.panel, undefined);
  page.sheetVisible = false;
  await page.incoming();
  assert.equal(page.panel, 'quick');
  assert.equal(page.routeLink, uri);
  assert.equal(page.quickSection, 'exchange');
  assert.equal(page.received, undefined);
  page.sheetVisible = false;
  await page.incoming();
  assert.deepEqual(page.received, [{ name: '', text: 'https://example.invalid/list', subscriptionLink: true }]);
  assert.deepEqual(await inputs.consumeIncoming(assert.fail), []);
  assert.throws(() => inputs.normalizeProfileLink(uri + '&url=https://example.invalid'), /invalid/);
  assert.deepEqual(filters, []);
  console.log('PASS one-shot route Want, deferred during an edit, isolated from the pending subscription');
}

async function checkFormats() {
  const android = file(row, { 3: 'builtin:appleDirect', 2: true }, { 3: 'builtin:systemDirect', 2: true },
    { 3: 'builtin:blockAds', 2: true }, { 3: 'builtin:blockAds', 2: false });
  const url = link(android);
  for (const input of [android, url, url.replace(/\+/g, ' '),
    prefix.replace('routeRule=', 'a=b&routeRule=') + encodeURIComponent(url.slice(prefix.length)) + '#fragment']) {
    const plan = await preview(input);
    assert.equal(plan.items.length, 3);
    assert.equal(plan.items[1].key, 'builtin:systemDirect');
    assert.equal(plan.items[1].enabled, false);
    assert.equal(plan.items[2].enabled, true);
    assert.deepEqual(plan.downloads, []);
    const rule = plan.items[0].rule;
    assert.deepEqual(rule.protocols, ['tls', 'http', 'quic', 'stun', 'dns', 'bittorrent']);
    assert.deepEqual(rule.domainRegexes, row[18]);
    assert.deepEqual(rule.sourcePorts, row[11]);
    assert.deepEqual(rule.sourceIPCidrs, row[14]);
    assert.equal(rule.network, 'tcp');
    const imported = exchange.applyRoutes(base, plan, [], false);
    valid(imported);
    assert.ok(imported.bypassLan && imported.cnDirect && imported.splitDns && imported.blockAds);
    assert.deepEqual(imported.ruleOrder.slice(0, 2), ['builtin:bypassLan', 'builtin:bypassRegion']);
  }
  assert.deepEqual(filters, Array(4).fill(row[19]));
  assert.deepEqual(patterns, Array(4).fill(row[18][0]));
  const named = await preview(JSON.stringify({ rules: [
    { name: 'custom', enabled: true, domain_regexes: row[18], domain_suffixes: row[16],
      network: 'tcp', outbound: 'direct_with_fragment', rule_sets: [
        'https://raw.githubusercontent.com/hiddify/hiddify-geo/rule-set/country/geosite-{region}.srs'] },
    { name: 'other', domainSuffixes: row[16], domainRegexes: row[18], outbound: 'block' }
  ] }));
  assert.deepEqual(named.downloads, []);
  assert.deepEqual(named.items[0].rule.ruleSets, [settings.BUILTIN_FILES[0]]);
  for (const item of named.items) {
    assert.deepEqual(item.rule.domainRegexes, row[18]);
    assert.deepEqual(item.rule.domainSuffixes, row[16]);
  }
  const many = Array.from({ length: 256 }, (_, i) => '^example-' + i);
  await preview(file({ ...row, 18: many }, row));
  assert.deepEqual(patterns.slice(-257), many.concat(row[18]));
  console.log('PASS v6.2.1 protobuf JSON, clipboard, duplicate built-ins, region references and named fields');
}

async function checkRoundTrip() {
  const config = exchange.applyRoutes(base, await preview(file(row)), [], true);
  assert.ok(config.bypassLan && config.cnDirect && config.splitDns);
  assert.deepEqual(config.ruleOrder.slice(1), settings.routingKeys(base));
  config.ruleSets = [
    { file: 'custom-local.srs', name: 'local', enabled: true, outbound: 'block' },
    { file: 'custom-remote.json', name: 'public', enabled: false, outbound: 'direct',
      url: 'https://example.invalid/set.json' }
  ];
  config.rules[0].ruleSets = [config.ruleSets[0].file, settings.BUILTIN_FILES[2]];
  config.ruleOrder.splice(1, 0, 'set:custom-local.srs');
  config.ruleOrder.push('set:custom-remote.json');
  model.selectRuleChoice(config, { filter: row[19], profile: 'private-profile', mode: 'node', node: 'private-name' });
  valid(config);
  const json = exchange.exportRoutes(config, false);
  const target = new URL(exchange.exportRoutes(config, true));
  const encoded = target.searchParams.get('routeRule');
  assert.ok(!encoded.includes(' '));
  assert.equal(JSON.parse(Buffer.from(encoded, 'base64').toString('utf8')), json);
  assert.ok(!json.includes('private-'));
  const savedRow = JSON.parse(json)[1][0];
  for (const [key, value] of Object.entries(row)) assert.deepEqual(savedRow[key], value);
  await assert.rejects(preview(json), /本地规则集/);
  const plan = await exchange.previewRoutes(config, json);
  const next = exchange.applyRoutes(config, plan, [], false);
  valid(next);
  assert.equal(exchange.exportRoutes(next, false), json);
  assert.deepEqual(next.ruleChoices, config.ruleChoices);
  assert.deepEqual(JSON.parse(JSON.stringify(next.ruleSets)), config.ruleSets);
  const original = JSON.stringify(config);
  const reset = model.resetRoutes(config);
  valid(reset);
  assert.deepEqual(reset.ruleChoices, []);
  assert.deepEqual(reset.rules, []);
  assert.deepEqual(reset.ruleOrder, settings.BUILTIN_ROUTES);
  assert.ok(reset.ruleSets.every(s => !s.enabled));
  assert.ok(reset.bypassLan && reset.cnDirect && reset.splitDns && !reset.systemDirect && !reset.blockAds);
  assert.equal(JSON.stringify(config), original);
  console.log('PASS mixed-order file and URI round trip, local references, private choice exclusion and reset');
  return config;
}

async function checkActions(config) {
  const writes = [], errors = [];
  let blocked = true;
  const main = component('pages/Index', ['pruneRuleChoices'], {
    async saveSettings(_context, next) {
      if (blocked) throw Error('interrupted');
      valid(next);
      writes.push(next);
    }
  });
  Object.assign(main, { profiles: [{ id: 'keep' }], config: settings.copySettings(config),
    active: true, inputContext: () => ({}), record: error => errors.push(error) });
  const retained = { filter: row[19], profile: 'keep', mode: 'auto', node: '' };
  model.selectRuleChoice(main.config, retained);
  await main.pruneRuleChoices();
  assert.equal(errors.length, 1);
  assert.equal(main.writing, false);
  assert.equal(main.config.ruleChoices.length, 2);
  blocked = false;
  await main.pruneRuleChoices();
  await main.pruneRuleChoices();
  assert.equal(writes.length, 1);
  assert.deepEqual(main.config.ruleChoices, [retained]);
  assert.deepEqual(main.config.ruleOrder, config.ruleOrder);
  console.log('PASS deleted subscription cleanup, retry after failed write, no reload of active VPN');
  let prompt;
  const page = component('settings/SettingsPage', ['edit', 'openItem', 'commitRule', 'remove', 'move'], {
    FILE_LABELS: model.FILE_LABELS
  });
  Object.assign(page, { config, navigate() {}, publish(next) { valid(next); this.config = next; },
    persist(next) { valid(next); this.config = next; }, getUIContext: () => ({ showAlertDialog: p => { prompt = p; } }) });
  const key = page.config.ruleOrder[0];
  page.openItem(key, true);
  const copy = page.editing;
  assert.ok(!copy.enabled && copy.id !== config.rules[0].id);
  page.commitRule(copy);
  assert.equal(page.config.ruleOrder[1], 'rule:' + copy.id);
  page.move(1, 3);
  assert.equal(page.config.ruleOrder[3], 'rule:' + copy.id);
  page.remove(copy.id);
  assert.equal(page.config.rules.length, 2);
  prompt.secondaryButton.action();
  assert.deepEqual(page.config.ruleChoices, config.ruleChoices);
  assert.deepEqual(page.config.ruleOrder, config.ruleOrder);
  page.remove(config.rules[0].id);
  prompt.secondaryButton.action();
  assert.deepEqual(page.config.ruleChoices, []);
  assert.ok(!page.config.ruleOrder.includes(key));
  page.openItem('builtin:bypassLan');
  assert.ok(prompt.message.includes('192.168.0.0/16') && page.config.bypassLan);
  console.log('PASS live row copy, move, confirmed delete, last-filter cleanup and read-only built-ins');
}

async function checkRegions() {
  assert.equal(settings.BUILTIN_FILES.length, model.FILE_LABELS.length);
  assert.deepEqual(settings.routingKeys(base), settings.BUILTIN_ROUTES);
  assert.equal(settings.routingKeys({...base, ruleOrder: undefined})[0], 'builtin:blockAds');
  assert.ok(settings.validateSettings({...base, routeRegion:'../untrusted'}, self));
  const custom = file({3:'dynamic', 2:true, 4:1, 5:['https://raw.githubusercontent.com/hiddify/hiddify-geo/rule-set/country/geosite-{region}.srs']});
  await assert.rejects(exchange.previewRoutes({...base,routeRegion:'other'},custom),/直连地区/);
  const ru = await exchange.previewRoutes({...base,routeRegion:'ru'},custom);
  assert.deepEqual(ru.items[0].rule.ruleSets,['geosite-ru.srs']);
  const br = await exchange.previewRoutes({...base,routeRegion:'br'},custom);
  assert.deepEqual(br.items[0].rule.ruleSets,[]);
  assert.deepEqual(br.items[0].rule.domainSuffixes,['br']);
  assert.deepEqual(br.downloads,[]);
  const page = component('settings/SettingsPage',['changeRegion'],{});
  Object.assign(page,{config:base,publish(next){valid(next);this.config=next;}});
  for (const region of settings.ROUTE_REGIONS) {
    page.changeRegion(region);
    const state = page.config;
    assert.equal(state.routeRegion,region);
    const rows = model.routeItems(state);
    const target = rows.find(row => row.key === 'builtin:bypassRegion');
    if (region === 'other') {
      assert.equal(target,undefined);
      assert.ok(!settings.libraryUsed('cn',state));
      continue;
    }
    const copy = model.editableRule(target);
    assert.equal(settings.validateRule(copy),'');
    assert.deepEqual(copy.ruleSets,settings.libraryFiles(region));
    assert.ok(copy.ruleSets.includes('geoip-'+region+'.srs'));
    if (['af','br','id','tr'].includes(region)) {
      assert.deepEqual(copy.domainSuffixes,[region]);
      assert.equal(copy.ruleSets.length,1);
    }
    const text = exchange.exportRoutes(state,false);
    assert.doesNotMatch(text,/undefined|\[null/);
    const plan = await exchange.previewRoutes(state,text);
    assert.deepEqual(plan.downloads,[]);
    const again = exchange.applyRoutes(state,plan,[],false);
    valid(again);
    assert.equal(again.routeRegion,region);
    assert.deepEqual(model.editableRule(rows.find(row => row.key === 'builtin:blockAds')).ruleSets,
      settings.libraryFiles('ads'));
    assert.deepEqual(model.editableRule(rows.find(row => row.key === 'builtin:systemDirect')).ruleSets,
      ['geosite-huawei.srs']);
  }
  page.changeRegion('cn');
  assert.equal(page.config.routeRegion,'cn');
  assert.ok(page.config.cnDirect);
  const policy = {...base,routeRegion:'ru',killSwitch:true,killSwitchCustomRouting:false};
  assert.ok(!settings.libraryUsed('ru',settings.effectiveSettings(policy)));
  assert.equal(policy.cnDirect,true);
  console.log('PASS regional order, Other, copied rule coverage, duplicate placeholder exclusions and kill switch');
}

async function checkStaging() {
  const addresses = ['https://example.invalid:8443?token=hidden', 'https://example.invalid/hidden/set.srs'];
  const plan = await preview(file({ ...row, 5: addresses }, { ...row, 5: [addresses[0]] }));
  assert.deepEqual(plan.downloads, addresses);
  assert.equal(exchange.ruleHost(addresses[0]), 'example.invalid:8443');
  for (const phase of ['download', 'dispose', 'save', 'ok']) {
    const created = [], discarded = [];
    let changes, complete = false;
    const sheet = component('settings/RouteTransfer', ['apply'], {
      async importRules(_context, name, outbound, _uri, url) {
        assert.ok(!name.includes('hidden'));
        if (phase === 'dispose') sheet.disposed = true;
        if (phase === 'download' && created.length) throw Error('failed');
        const set = { file: 'custom-' + created.length + '.srs', enabled: true, name, outbound, url };
        created.push(set);
        return set;
      },
      async discardRules(_context, sets) { discarded.push(...sets); }
    });
    Object.assign(sheet, { plan, config: base, context: () => ({}), selfBundle: self,
      getUIContext: () => ({ getPromptAction: () => ({ showToast() {} }) }),
      async onSave(next) { valid(next); changes = next; return phase === 'ok'; },
      onDone() { complete = true; } });
    assert.equal(created.length, 0);
    await sheet.apply(true);
    assert.equal(sheet.busy, false);
    assert.equal(complete, phase === 'ok');
    assert.deepEqual(discarded, complete ? [] : created);
    if (phase === 'download' || phase === 'dispose') {
      assert.equal(changes, undefined);
      assert.equal(created.length, 1);
    } else {
      assert.deepEqual(changes.rules[0].ruleSets, created.map(c => c.file));
      assert.ok(changes.ruleSets.every(s => !s.enabled));
    }
  }
  assert.deepEqual(base, settings.defaultSettings());
  console.log('PASS delayed downloads, redacted host, deduplication and rollback on failure or close');
}

async function checkInvalid() {
  for (const bad of [null, [], { ...row, 4: 9 }, { ...row, 12: [6] }, { ...row, 5: ['http://example.invalid'] },
    { ...row, 5: ['https://u:p@example.invalid'] }, { ...row, 5: ['local:../../private'] },
    { ...row, 3: 'x\nfake' }, { ...row, 19: '[' }, { ...row, 18: ['('] }, { ...row, 19: true },
    { ...row, 6: ['app'] }, { ...row, processNames: ['process'] }, { ...row, process_paths: ['path'] },
    { ...row, 20: ['unknown'] }, { ...row, domain: [] }, { ...row, domain_regx: [] },
    { ...row, 15: null }, { 3: 'empty' }, { ...row, 5: Array.from({ length: 17 }, (_, i) =>
      'https://example.invalid/' + i) }]) {
    await assert.rejects(preview(file(bad)));
  }
  const uri = link(file(row));
  for (const bad of ['', '{}', '[]', 'null', 'x'.repeat(4 * 1024 * 1024 + 1), file(...Array(149).fill(row)),
    prefix + '%zz', uri + '&routeRule=x', uri + '!', uri.replace('routeRule=', 'url=')]) {
    await assert.rejects(preview(bad));
  }
  const tooLarge = exchange.applyRoutes(base, await preview(file(row)), [], true);
  tooLarge.rules[0].domainKeywords = Array.from({ length: 256 }, (_, i) => 'x'.repeat(230) + i);
  valid(tooLarge);
  assert.throws(() => exchange.exportRoutes(tooLarge, true), /保存文件/);
  assert.ok(exchange.exportRoutes(tooLarge, false));
  console.log('PASS malformed links, unsafe references, unsupported conditions, invalid regex and size bounds');
}

(async () => {
  await checkWant();
  await checkFormats();
  await checkActions(await checkRoundTrip());
  await checkRegions();
  await checkStaging();
  await checkInvalid();
})().catch(error => { console.error(error); process.exitCode = 1; });
