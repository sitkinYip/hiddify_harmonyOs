// Run Use-DevEco.ps1 first. No network, picker, profile or device storage is accessed.
// The Go validator is exercised separately. This tests its ArkTS callers and publication order.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const source = name => fs.readFileSync(path.join(__dirname, '../entry/src/main/ets', name + '.ets'), 'utf8');
function load(text, kits, globals = {}) {
  const js = ts.transpileModule(text, {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText;
  const target = {};
  new Function('exports', 'require', ...Object.keys(globals), js)(target, key => kits[key], ...Object.values(globals));
  return target;
}
function methods(file, names) {
  const text = source(file);
  return 'export class Actions {\n' + names.map(name => {
    const match = text.match(new RegExp('^  private (?:async )?' + name + '\\([\\s\\S]*?^  }', 'm'));
    assert.ok(match, name);
    return match[0];
  }).join('\n') + '\n}';
}

const editorMethods = methods('settings/RuleSetsEditor', ['edit', 'chooseFile', 'change']);
const pageMethods = methods('pages/Index', ['networkOptions', 'persistSettings']);
const limit = 12 * 1024 * 1024;
const folder = '/test/rules/';
const uri = 'file:///test/Local%20rules.json';
const remote = 'https://rules.invalid/test.srs';
const json = Buffer.from('{"version":3,"rules":[{"domain":["example.invalid"]}]}');
const binary = Buffer.from([83, 82, 83, 3, 32, 65, 0, 9]);
const raw = input => Uint8Array.from(input).buffer;
const names = ['geosite-cn.srs', 'geoip-cn.srs', 'geosite-ads.srs', 'geosite-cn-extra.srs', 'geosite-ads-extra.srs',
  'geosite-malware.srs', 'geosite-phishing.srs', 'geosite-cryptominers.srs', 'geoip-malware.srs', 'geoip-phishing.srs'];
const builtIn = name => Buffer.from('SRS-' + name);
const options = { cnDirect: true, blockAds: true };
const tick = () => new Promise(resolve => setImmediate(resolve));

function fixture() {
  let sequence = 0;
  const files = new Map([[uri, json]]);
  const openFiles = new Map();
  const state = { files, dir: false, select: [uri], fail: '', reads: [], writes: [], validated: [],
    valid: 1, code: 200, response: raw(binary), requests: [], destroyed: 0, resources: [], events: [] };
  const fail = key => { if (state.fail === key) throw Error('private test failure'); };
  const fileIo = {
    OpenMode: { READ_ONLY: 0, CREATE: 1, WRITE_ONLY: 2 },
    async access(file) { return file === '/test/rules' ? state.dir : files.has(file); },
    async mkdir(dir, recursive) {
      assert.equal(dir, '/test/rules');
      assert.equal(recursive, true);
      fail('mkdir');
      state.dir = true;
    },
    async open(file, mode) {
      if (mode === 0) {
        fail('open-source');
        if (!files.has(file)) throw Error('missing');
      } else {
        assert.equal(mode, 3);
        assert.match(file, /\.tmp$/);
        assert.ok(!files.has(file));
        fail('open-temp');
        files.set(file, Buffer.alloc(0));
      }
      const descriptor = { fd: ++sequence, file, offset: 0 };
      openFiles.set(descriptor.fd, descriptor);
      return descriptor;
    },
    async stat(fd) {
      const file = typeof fd === 'string' ? fd : openFiles.get(fd).file;
      fail('stat');
      return { isFile: () => !state.directory, size: state.size ?? files.get(file).byteLength };
    },
    async read(fd, destination) {
      const item = openFiles.get(fd);
      const bytes = files.get(item.file);
      fail('read');
      const count = Math.min(bytes.length - item.offset, destination.byteLength, state.readStep ?? Infinity);
      new Uint8Array(destination).set(bytes.subarray(item.offset, item.offset + count));
      item.offset += count;
      state.reads.push(count);
      return count;
    },
    async write(fd, data) {
      const file = openFiles.get(fd).file;
      fail('write');
      const chunk = Buffer.from(data).subarray(0, state.writeStep ?? data.byteLength);
      state.writes.push(chunk.length);
      files.set(file, Buffer.concat([files.get(file), chunk]));
      return chunk.length;
    },
    async fsync(fd) { fail('sync'); openFiles.get(fd).synced = true; },
    async close(file) {
      assert.ok(openFiles.delete(file.fd));
      if (file.synced) state.events.push(['closed', file.file]);
      if (file.file.endsWith('.tmp')) fail('close');
    },
    async rename(from, to) {
      assert.ok(state.events.some(event => event[0] === 'closed' && event[1] === from));
      fail('rename');
      if (state.fail === 'marker' && !to.endsWith('.srs')) throw Error('marker');
      files.set(to, files.get(from));
      files.delete(from);
      state.events.push(['published', to]);
    },
    async unlink(file) { fail('unlink'); files.delete(file); state.events.push(['deleted', file]); }
  };
  const ctx = { filesDir: '/test', resourceManager: {
    async getRawFileContent(file) {
      fail('resource');
      const name = file.slice('hdy-rules/'.length);
      assert.ok(file.startsWith('hdy-rules/') && settings.BUILTIN_FILES.includes(name));
      state.resources.push(name);
      // Simulate a view with nonzero offset and bytes outside the resource.
      const buffer = Uint8Array.from(Buffer.concat([Buffer.from('_'), builtIn(name), Buffer.from('_')]));
      return buffer.subarray(1, buffer.length - 1);
    }
  } };
  class DocumentViewPicker {
    constructor(host) { assert.equal(host, ctx); }
    async select(opts) {
      assert.equal(opts.maxSelectNumber, 1);
      assert.match(opts.fileSuffixFilters[0], /\.srs,\.json/);
      fail('pick');
      return state.select;
    }
  }
  const http = { RequestMethod: { GET: 'GET' }, HttpDataType: { ARRAY_BUFFER: 3 }, createHttp() {
    return {
      async request(url, opts) {
        state.requests.push({ url, opts });
        if (state.wait) await state.wait;
        fail('http');
        return { responseCode: state.code, result: state.response };
      },
      destroy() { state.destroyed++; }
    };
  } };
  const core = { async validateRules(data, binary) {
    state.validated.push({ data: Buffer.from(data), binary });
    fail('validate');
    return state.valid;
  } };
  const kits = {
    '@kit.ArkTS': {
      util: { generateRandomUUID: () => 'id-' + (++sequence),
        TextEncoder: { create: () => ({ encodeInto: s => Buffer.from(s) }) } },
      url: { URL: { parseURL: text => new URL(text) } }
    },
    '@kit.NetworkKit': { http }, '@kit.CoreFileKit': { fileIo, picker: { DocumentViewPicker } },
    'libhiddify.so': { default: core }
  };
  const settings = load(source('settings/SettingsStore'), kits);
  kits['./SettingsStore'] = settings;
  const api = load(source('settings/RuleFiles'), kits);
  const deps = { ...settings, ...api, ...load(source('settings/TunnelOptions'), kits), VpnState: { Idle: 0, Starting: 1, Reloading: 5, Unconfirmed: 7 },
    async saveSettings(_host, value) {
    state.events.push(['commit', value.ruleSets.map(s => s.file)]);
    fail('database');
  } };
  const Page = load(pageMethods, {}, deps).Actions;
  const Editor = load(editorMethods, {}, deps).Actions;
  const page = Object.assign(new Page(), { config: settings.defaultSettings(), profiles: [],
    vpnStatus: deps.VpnState.Idle, switching: -2, controller: { settingsSession: () => '' },
    syncDesktop() {}, ruleSchedule: { configure() {} },
    getUIContext: () => ({ getHostContext: () => ctx }), notifyFailure(text) { state.notice = text; } });
  const editor = Object.assign(new Editor(), { config: page.config, context: () => ctx,
    getUIContext: () => ({ getPromptAction: () => ({ showToast: () => { state.toast = true; } }) }),
    onSave: async next => {
      const saved = await page.persistSettings(next);
      if (saved) editor.config = page.config;
      return saved;
    }
  });
  function clean() {
    assert.equal(openFiles.size, 0);
    assert.deepEqual([...files.keys()].filter(name => name.endsWith('.tmp')), []);
    assert.equal(state.destroyed, state.requests.length);
  }
  return Object.assign(state, { api, ctx, page, editor, clean, custom: () =>
    [...files.keys()].filter(file => file.startsWith(folder + 'custom-')).sort(),
    local: () => api.importRules(ctx, 'Local', 'direct', uri, remote),
    download: (url = remote) => api.importRules(ctx, 'Remote', 'block', '', url) });
}

async function localTests() {
  const t = fixture();
  await t.editor.chooseFile();
  assert.equal(t.editor.name, 'Local rules');
  assert.equal(t.editor.uri, uri);
  t.select = [];
  assert.equal(await t.api.pickRuleFile(t.ctx), '');
  t.fail = 'pick';
  await assert.rejects(t.api.pickRuleFile(t.ctx), /无法选择/);
  t.fail = '';
  const large = Buffer.concat([json, Buffer.alloc(70000, 32)]);
  t.files.set(uri, large);
  t.readStep = 22000;
  t.writeStep = 17000;
  const set = await t.local();
  assert.ok(t.reads.length > 3 && t.writes.length > 4);
  assert.match(set.file, /^custom-.*\.json$/);
  assert.equal(set.url, undefined);
  assert.equal(set.outbound, 'direct');
  assert.ok(set.enabled && set.updatedAt);
  assert.deepEqual(t.validated, [{ data: large, binary: false }]);
  assert.deepEqual(t.files.get(folder + set.file), large);
  t.files.set(uri, binary);
  const second = await t.local();
  assert.match(second.file, /\.srs$/);
  assert.equal(t.validated.at(-1).binary, true);
  assert.equal(t.requests.length, 0);
  t.clean();
  for (const cause of [{ size: 0 }, { size: 3 }, { size: limit + 1 }, { directory: true },
    { fail: 'open-source' }, { fail: 'stat' }, { fail: 'read' }, { readStep: 0 }, { size: json.length + 1 }]) {
    const f = Object.assign(fixture(), cause);
    await assert.rejects(f.local(), /sing-box/);
    assert.equal(f.validated.length, 0);
    assert.deepEqual(f.custom(), []);
    f.clean();
  }
  for (const fail of ['mkdir', 'open-temp', 'write', 'sync', 'close', 'rename', 'zero']) {
    const f = Object.assign(fixture(), { fail });
    if (fail === 'zero') f.writeStep = 0;
    await assert.rejects(f.local(), /无法创建规则目录|无法保存规则集/);
    assert.deepEqual(f.custom(), []);
    f.clean();
  }
  console.log('PASS file picker, JSON and SRS detection by content, partial IO, limits, write failures and cleanup');
}

async function networkTests() {
  const t = fixture();
  for (const url of ['http://rules.invalid/', 'file:///test', 'https://name:pass@rules.invalid/',
    'https://rules.invalid/%xx', remote + '#fragment', remote + 'a'.repeat(2048)]) {
    await assert.rejects(t.download(url), /HTTPS/);
  }
  assert.equal(t.requests.length, 0);
  const rule = await t.download();
  assert.equal(rule.url, remote);
  assert.match(rule.file, /\.srs$/);
  assert.deepEqual(t.files.get(folder + rule.file), binary);
  assert.deepEqual(t.requests, [{ url: remote, opts: { method: 'GET', usingCache: false, maxLimit: limit,
    maxRedirects: 0, connectTimeout: 10000, readTimeout: 20000, expectDataType: 3 } }]);
  t.response = raw(json);
  const updated = await t.download();
  assert.match(updated.file, /\.json$/);
  assert.deepEqual(t.files.get(folder + rule.file), binary);
  t.clean();
  for (const cause of [{ code: 301 }, { code: 404 }, { code: 503 }, { fail: 'http' }, { response: 'not bytes' },
    { response: new ArrayBuffer(0) }, { response: new ArrayBuffer(limit + 1) }, { valid: 0 }, { valid: -1 },
    { fail: 'validate' }]) {
    const f = Object.assign(fixture(), cause);
    await assert.rejects(f.download(), /下载失败|sing-box/);
    assert.deepEqual(f.custom(), []);
    assert.equal(f.requests.length, 1);
    f.clean();
  }
  console.log('PASS HTTPS validation, no redirect, network and parser failures, old file retention');
}

async function cachedRules() {
  const t = fixture();
  await t.api.ensureRules(t.ctx, {});
  assert.ok(!t.dir);
  const regional = fixture();
  await regional.api.ensureRules(regional.ctx, {cnDirect:true, routeRegion:'other'});
  assert.ok(!regional.dir);
  await regional.api.ensureRules(regional.ctx, {cnDirect:true, routeRegion:'ru',systemDirect:true,
    rules:[{enabled:true,ruleSets:['geoip-br.srs']}]});
  assert.deepEqual(regional.resources,['geosite-huawei.srs','geosite-ru.srs','geoip-ru.srs','geoip-br.srs']);
  regional.clean();
  await t.api.ensureRules(t.ctx, { blockAds: true });
  assert.deepEqual(t.resources, [names[2], ...names.slice(4)]);
  await t.api.ensureRules(t.ctx, options);
  for (const name of names) assert.deepEqual(t.files.get(folder + name), builtIn(name));
  assert.equal(t.resources.length, names.length);
  await t.api.ensureRules(t.ctx, options);
  assert.equal(t.resources.length, names.length);
  // Losing either side of the cache must refresh only that resource.
  const marker = [...t.files.keys()].find(key => key.startsWith(folder + names[1] + '.'));
  assert.ok(marker);
  t.files.delete(marker);
  t.files.delete(folder + names[2]);
  await t.api.ensureRules(t.ctx, options);
  assert.deepEqual(t.resources.slice(names.length), [names[1], names[2]]);
  t.files.set(folder + names[0], Buffer.alloc(0));
  await t.api.ensureRules(t.ctx, options);
  assert.deepEqual(t.resources.slice(names.length + 2), [names[0]]);
  assert.deepEqual(t.files.get(folder + names[0]), builtIn(names[0]));
  t.clean();
  const both = fixture();
  await Promise.all([both.api.ensureRules(both.ctx, options), both.api.ensureRules(both.ctx, options)]);
  for (const name of names) assert.deepEqual(both.files.get(folder + name), builtIn(name));
  both.clean();
  for (const fail of ['resource', 'sync', 'marker']) {
    const f = Object.assign(fixture(), { fail });
    await assert.rejects(f.api.ensureRules(f.ctx, options), /内置规则集/);
    f.clean();
    f.fail = '';
    await f.api.ensureRules(f.ctx, options);
    for (const name of names) assert.deepEqual(f.files.get(folder + name), builtIn(name));
    f.clean();
  }
  console.log('PASS opt-in built-ins, byte offsets, cache reuse, missing files, cold starts and retry');
}

async function transactions() {
  const t = fixture();
  const e = t.editor;
  e.edit();
  e.name = 'First';
  e.address = remote;
  await e.change('', 'save');
  const old = t.page.config.ruleSets[0];
  assert.equal(old.url, remote);
  const first = folder + old.file;
  await e.change(old.file, 'toggle');
  assert.equal(e.config.ruleSets[0].enabled, false);
  assert.equal(old.enabled, true);
  for (const fail of ['http', 'validate', 'write', 'sync', 'rename', 'database']) {
    t.fail = fail;
    await e.change(old.file, 'refresh');
    if (fail === 'validate') assert.match(e.error, /sing-box/);
    assert.equal(e.config.ruleSets[0].file, old.file);
    assert.deepEqual(t.custom(), [first]);
    assert.deepEqual(t.files.get(first), binary);
    assert.equal(e.busy, false);
    t.clean();
  }
  t.fail = '';
  t.response = raw(json);
  t.events = [];
  await e.change(old.file, 'refresh');
  const next = e.config.ruleSets[0];
  assert.equal(next.enabled, false);
  assert.notEqual(next.file, old.file);
  assert.deepEqual(t.events.map(event => event[0]), ['closed', 'published', 'commit', 'deleted']);
  assert.deepEqual(t.custom(), [folder + next.file]);
  assert.ok(t.toast);
  const requests = t.requests.length;
  e.edit(next);
  e.name = 'Renamed';
  await e.change(next.file, 'save');
  assert.equal(t.requests.length, requests);
  assert.equal(e.config.ruleSets[0].name, 'Renamed');
  await e.change(old.file, 'toggle');
  assert.match(e.error, /已变更/);
  t.fail = 'database';
  await e.change(next.file, 'delete');
  assert.deepEqual(t.custom(), [folder + next.file]);
  t.fail = '';
  await e.change(next.file, 'delete');
  assert.deepEqual(t.custom(), []);
  const protectedFiles = ['custom-../x.srs', '../custom-other.json', 'geosite-cn.srs', 'custom-bad.exe', 'custom-x.json.tmp'];
  for (const file of protectedFiles) t.files.set(folder + file, binary);
  await t.api.discardRules(t.ctx, protectedFiles.map(file => ({ file })));
  for (const file of protectedFiles) {
    assert.ok(t.files.has(folder + file));
    t.files.delete(folder + file);
  }
  t.clean();
  let resume;
  const late = fixture();
  late.wait = new Promise(resolve => { resume = resolve; });
  late.editor.edit();
  late.editor.name = 'Late';
  late.editor.address = remote;
  const pending = late.editor.change('', 'save');
  await tick();
  await late.editor.change('', 'save');
  assert.equal(late.requests.length, 1);
  late.editor.gone = true;
  resume();
  await pending;
  assert.deepEqual(late.custom(), []);
  assert.equal(late.page.config.ruleSets.length, 0);
  late.clean();
  console.log('PASS staging, rollback after database failure, disabled refresh, deletion guard and dismissal');
}

(async () => {
  await localTests();
  await networkTests();
  await cachedRules();
  await transactions();
})().catch(error => { console.error(error); process.exitCode = 1; });
