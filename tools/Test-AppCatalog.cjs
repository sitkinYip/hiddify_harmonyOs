// PowerShell: & .\tools\harmonyos-windows\scripts\Use-DevEco.ps1
//             node .\tools\Test-AppCatalog.cjs
// All catalog entries, file paths and picker results below are synthetic.
// The host reads only source code, SDK TypeScript and bundled SVG resources.
const assert = require('node:assert/strict');
const { DatabaseSync } = require('node:sqlite');
const fs = require('node:fs');
const path = require('node:path');
if (!process.env.DEVECO_SDK_HOME) throw Error('Run Use-DevEco.ps1 first.');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const root = path.join(__dirname, '../entry/src/main');
const source = name => fs.readFileSync(path.join(root, 'ets/settings', name + '.ets'), 'utf8');
function load(name, kits = {}) {
  const script = ts.transpileModule(source(name), {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText;
  const exports = {};
  new Function('exports', 'require', '$r', script)(exports, id => {
    assert.ok(Object.hasOwn(kits, id), 'Unexpected SDK dependency ' + id);
    return kits[id];
  }, id => id);
  return exports;
}

const self = 'org.example.self';
const context = { applicationInfo: { name: self }, cacheDir: '/fake/cache' };
const staging = context.cacheDir + '/hiddify-apps.json';
const choice = 'file:///fake/example.json';
const entry = (bundleName, label) => ({ bundleName, label });
const a = entry('org.example.a', 'Alpha');
const b = entry('org.example.b', 'Alpha');
const c = entry('org.example.c', '星云');
const unknown = 'org.example.manual';
const pixel = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
const ids = items => items.map(item => item.bundleName);

function testParseAndFilter(api) {
  const { parseCatalog, filterApps } = api;
  const parse = list => parseCatalog(JSON.stringify(list), self);
  assert.throws(() => parseCatalog('not json', self));
  for (const bad of [null, {}, 1, [], [null, 2, {}], [entry(self, 'Self')]]) assert.throws(() => parse(bad));
  const invalid = ['', 'bad', 'bad..name', '.bad.name', 'bad.name.', 'org.ex ample', '9org.name',
    'org.雪', 'org.bad/name', 'org.test-name', 'org.' + 'x'.repeat(125)];
  const exact = 'org.' + 'z'.repeat(124);
  const items = parseCatalog(' \uFEFF\n' + JSON.stringify([
    ...invalid.map(id => entry(id, 'Ignored')), entry(exact, 'X'.repeat(105)),
    null, {}, entry('org.fake.num', 34), entry(34, 'bad'), entry(' ' + self + ' ', 'Self'),
    entry('org.example.service', '$string:unresolved'), entry('org.example.stub', ' \t '),
    { ...b, privateField: 'ignored', icon: 'https://example.invalid/icon.svg' },
    entry(' org.example.a ', ' Alpha '), entry(a.bundleName, 'Duplicate'),
    entry(c.bundleName, '\u0000星\u202e云\u2069\u007f')
  ]), self);
  assert.equal(items.length, 6);
  assert.deepEqual(items.filter(app => app.label === 'Alpha'), [a, b]);
  assert.deepEqual(items.find(app => app.bundleName === c.bundleName), c);
  assert.equal(items.find(app => app.bundleName === exact).label.length, 100);
  assert.ok(items.slice(-2).every(app => app.label === app.bundleName));
  const boundary = 'A'.repeat(99) + '🚀';
  assert.equal(parse([entry(a.bundleName, boundary + 'Z')])[0].label, boundary);
  assert.deepEqual(parse([entry(a.bundleName, '$string:unresolved'), a]), [a]);
  const png = { ...a, iconData: pixel };
  assert.deepEqual(parse([png]), [png]);
  assert.deepEqual(parse([a, png]), [png]);
  assert.deepEqual(parse([png, a]), [png]);
  const wide = Buffer.from(pixel, 'base64');
  wide.writeUInt32BE(513, 16);
  for (const bad of [null, 42, 'file:///local.png', 'https://example.invalid/icon.png',
    'data:image/png;base64,' + pixel, pixel.slice(0, -4), wide.toString('base64'), pixel.repeat(2500)]) {
    assert.deepEqual(parse([{ ...a, iconData: bad }]), [a]);
  }
  const many = Array.from({ length: 5000 }, (_, i) => entry('org.example.app_' + i, 'Example'));
  assert.equal(parse(many).length, 5000);
  assert.throws(() => parse(many.concat(a)));

  const list = [a, b, c];
  const selected = [b.bundleName, unknown];
  assert.deepEqual(filterApps(list, [], '  alPHA ', false), [a, b]);
  assert.deepEqual(filterApps(list, selected, 'ALpha', true), [b]);
  assert.deepEqual(filterApps(list, selected, '云', false), [c]);
  assert.deepEqual(filterApps(list, selected, '云', true), []);
  assert.deepEqual(filterApps(list, selected, 'EXAMPLE.B', false), [b]);
  assert.deepEqual(filterApps(list, selected, 'manual', true), [entry(unknown, unknown)]);
  assert.deepEqual(ids(filterApps([], selected, '', true)).sort(), selected.slice().sort());
  assert.deepEqual(filterApps([], [unknown, unknown], '', true), [entry(unknown, unknown)]);
  assert.deepEqual(ids(filterApps(list, selected, '', false)).sort(), ids(list).concat(unknown).sort());
  assert.deepEqual(list, [a, b, c]);
  assert.deepEqual(selected, [b.bundleName, unknown]);
}

function testMarks() {
  // Personal artwork must never enter a distributable build, even if ignored by Git.
  assert.equal(fs.existsSync(path.join(root, 'resources/rawfile/routing-icons')), false);
  const { appMark: mark } = load('AppMarks');
  const appMark = (label, bundleName) => mark(label, bundleName)?.icon;
  assert.equal(mark('微信', '').color, '#06AB55');
  assert.equal(mark('Alipay', '').color, '#1677FF');
  const colors = [...source('AppMarks').matchAll(/color: '(#[0-9A-F]{6})'/g)];
  assert.ok(colors.length >= 109);
  for (const [, color] of colors) {
    const [r, g, b] = color.slice(1).match(/../g).map(s => parseInt(s, 16) / 255)
      .map(x => x <= 0.04045 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4);
    assert.ok(1.05 / (0.2126 * r + 0.7152 * g + 0.0722 * b + 0.05) >= 3, color);
  }
  // Brand strings here are lookup keys checked against public assets, not an installed app list.
  assert.equal(appMark('  WeChat ', ''), 'app.media.hdy_app_wechat');
  assert.equal(appMark('微信', ''), appMark('WeChat', ''));
  assert.equal(appMark('  GOOGLE   MAPS ', ''), 'app.media.hdy_app_googlemaps');
  assert.equal(appMark('Alias', 'com.tencent.mqq'), 'app.media.hdy_app_qq');
  assert.equal(appMark('WeChat', 'com.tencent.mqq'), 'app.media.hdy_app_qq');
  for (const bad of ['QQ音乐', 'WeChat Helper', 'Example', '微 信', '']) {
    assert.equal(appMark(bad, 'org.example.unmapped'), undefined);
  }
  assert.equal(appMark('Unknown', 'com.tencent.mqq.fake'), undefined);
  const keys = [...source('AppMarks').matchAll(/\$r\('app\.media\.(hdy_app_[a-z0-9_]+)'\)/g)].map(m => m[1]);
  const files = new Set(keys);
  assert.ok(files.size > 0);
  for (const key of files) {
    const svg = fs.readFileSync(path.join(root, 'resources/base/media', key + '.svg'), 'utf8');
    assert.match(svg, /<svg\b/);
    assert.match(svg, /<path\b/);
    assert.doesNotMatch(svg, /<(?:script|image|foreignObject)\b|(?:href|onload)\s*=/i);
  }
  return files.size;
}

function fixture() {
  const db = new DatabaseSync(':memory:');
  const files = new Map(), handles = new Map();
  const state = { files, handles, db, picks: [], opens: [], cursors: 0 };
  const fileIo = {
    OpenMode: { READ_ONLY: 0 },
    async access(file) { return files.has(file); },
    async open(file, mode) {
      assert.equal(mode, 0);
      assert.ok(files.has(file));
      const fd = 41;
      assert.ok(!handles.has(fd));
      handles.set(fd, { bytes: Buffer.from(files.get(file)), offset: 0 });
      return { fd };
    },
    async stat(fd) { return { size: handles.get(fd).bytes.length }; },
    async read(fd, output) {
      const file = handles.get(fd);
      if (state.truncated) return 0;
      // Split UTF-8 characters across reads, as allowed by fileIo.read.
      const n = Math.min(file.bytes.length - file.offset, output.byteLength, 7);
      new Uint8Array(output).set(file.bytes.subarray(file.offset, file.offset + n));
      file.offset += n;
      return n;
    },
    async close(file) { assert.ok(handles.delete(file.fd)); },
    async unlink(file) { if (!files.delete(file)) throw Error('Absent'); }
  };
  class DocumentViewPicker {
    constructor(ctx) { assert.equal(ctx, context); }
    async select(options) {
      assert.equal(options.maxSelectNumber, 1);
      return state.picks;
    }
  }
  const relationalStore = {
    SecurityLevel: { S3: 3 },
    async getRdbStore(ctx, config) {
      assert.equal(ctx, context);
      state.opens.push(config);
      return {
        async executeSql(sql, args = []) {
          if (state.rejectWrites) throw Error('INTERNAL_WRITE_FAILURE');
          db.prepare(sql).run(...args);
        },
        async queryByStep(sql, args = []) {
          if (state.rejectReads) throw Error('INTERNAL_READ_FAILURE');
          const statement = db.prepare(sql);
          statement.setReturnArrays(true);
          const rows = statement.all(...args);
          let i = -1;
          state.cursors++;
          return {
            goToNextRow: () => ++i < rows.length,
            getString: col => rows[i][col], getLong: col => rows[i][col],
            close: () => state.cursors--
          };
        },
        async close() {}
      };
    }
  };
  state.api = load('AppCatalog', {
    './SettingsStore': {databaseName: async (ctx, name) => name},
    '@kit.AbilityKit': {},
    '@kit.ArkTS': { util: { Base64Helper: class {
      decodeSync(text) { return Buffer.from(text, 'base64'); }
    }, TextDecoder: { create: () => ({
      decodeToString: bytes => new TextDecoder().decode(bytes)
    }) } } },
    '@kit.ArkData': { relationalStore },
    '@kit.CoreFileKit': { fileIo, picker: { DocumentViewPicker } }
  });
  return state;
}

async function testStorage(state) {
  const catalog = new state.api.CatalogStore(context);
  const empty = { updated: 0, apps: [] };
  assert.equal(await catalog.importPending(), undefined);
  assert.equal(state.opens.length, 0);
  assert.deepEqual(await catalog.load(), empty);
  assert.deepEqual(state.opens, [{ name: 'routing-apps.db', securityLevel: 3, encrypt: true }]);
  assert.equal(await catalog.choose(), undefined);
  state.files.set(staging, JSON.stringify([c, { ...a, iconData: pixel }]));
  const first = await catalog.importPending();
  assert.ok(first.updated > 0);
  assert.equal(first.apps.find(app => app.bundleName === a.bundleName).iconData, pixel);
  assert.deepEqual(ids(first.apps).sort(), [a.bundleName, c.bundleName]);
  assert.ok(!state.files.has(staging));
  assert.deepEqual(await catalog.load(), first);
  state.files.set(staging, 'invalid');
  await assert.rejects(catalog.load());
  assert.ok(!state.files.has(staging));
  assert.deepEqual(await catalog.load(), first);
  state.picks = [choice];
  for (const bad of ['', '[', '[]', ' '.repeat(2 * 1024 * 1024 + 1), JSON.stringify([entry(self, 'Self')])]) {
    state.files.set(choice, bad);
    await assert.rejects(catalog.choose());
    assert.equal(state.handles.size, 0);
    assert.deepEqual(await catalog.load(), first);
  }
  state.files.set(choice, JSON.stringify([b]));
  state.truncated = true;
  await assert.rejects(catalog.choose());
  state.truncated = false;
  state.rejectWrites = true;
  await assert.rejects(catalog.choose(), err => !err.message.includes('INTERNAL_WRITE_FAILURE'));
  state.rejectWrites = false;
  assert.deepEqual(await catalog.load(), first);
  const updated = await catalog.choose();
  assert.deepEqual(updated.apps, [b]);
  assert.ok(state.files.has(choice));
  await catalog.close();
  assert.deepEqual(await catalog.load(), updated);
  assert.equal(state.opens.length, 2);
  assert.equal(state.db.prepare('SELECT count(*) n FROM catalog').get().n, 1);
  state.files.set(staging, JSON.stringify([a]));
  await catalog.clear();
  assert.deepEqual(await catalog.load(), empty);
  assert.ok(state.files.has(choice));
  assert.equal(state.handles.size, 0);
  assert.equal(state.cursors, 0);
  await catalog.close();
}

async function testCustom(state) {
  const { validateCustom, CatalogStore } = state.api;
  const store = new CatalogStore(context);
  const invalidIds = [null, 42, '', '  ', self, ' ' + self + ' ', 'bad', 'bad..name', 'bad.name.',
    '9bad.name', 'org.雪', 'org.a\n', 'org.a\x00', 'org.a/b', "abc.x' OR 1=1", 'org.' + 'x'.repeat(125)];
  const invalidNames = [null, 42, '', '　 ', '星\x00云', '星\x7f云', '星\n云', '星\u202e云', '\u200b',
    '\u2066星云', '$string:unresolved', '星'.repeat(101)];
  for (const bad of [null, {}, ...invalidIds.map(id => entry(id, 'PRIVATE_MARKER')),
    ...invalidNames.map(label => entry('org.PRIVATE_MARKER', label))]) {
    const error = validateCustom(bad, self);
    assert.ok(error && !error.includes('PRIVATE_MARKER'));
    await assert.rejects(store.saveCustom(bad), err => err.message === error);
  }
  for (const id of invalidIds) await assert.rejects(store.deleteCustom(id));
  assert.deepEqual(await store.listCustom(), []);
  const schema = state.db.prepare('PRAGMA table_info(custom_apps)').all();
  assert.deepEqual(schema.map(col => col.name), ['bundleName', 'label']);
  const boundary = entry('org.' + 'Z'.repeat(124), '星'.repeat(99) + '🚀');
  assert.equal(validateCustom(boundary, self), '');
  await store.saveCustom(boundary);
  assert.deepEqual(await store.listCustom(), [boundary]);
  await store.deleteCustom(boundary.bundleName);
  await store.saveCustom({ ...entry(' ' + a.bundleName + ' ', '  Alpha  '), iconData: pixel });
  await store.saveCustom(b);
  assert.deepEqual(await store.listCustom(), [a, b]);
  const renamed = entry(a.bundleName, "星云's 应用");
  await store.saveCustom(renamed);
  await store.close();
  assert.deepEqual(await store.listCustom(), [b, renamed]);
  state.files.set(staging, JSON.stringify([a]));
  assert.deepEqual((await store.importPending()).apps, [a]);
  assert.deepEqual(await store.listCustom(), [b, renamed]);
  state.files.set(choice, JSON.stringify([b]));
  state.picks = [choice];
  assert.deepEqual((await store.choose()).apps, [b]);
  await store.deleteCustom(b.bundleName);
  assert.deepEqual((await store.load()).apps, [b]);
  await store.clear();
  assert.deepEqual(await store.listCustom(), [renamed]);
  state.rejectWrites = true;
  await assert.rejects(store.saveCustom(a), err => !err.message.includes('INTERNAL_WRITE_FAILURE'));
  await assert.rejects(store.deleteCustom(a.bundleName), err => !err.message.includes('INTERNAL_WRITE_FAILURE'));
  state.rejectWrites = false;
  state.rejectReads = true;
  await assert.rejects(store.listCustom(), err => !err.message.includes('INTERNAL_READ_FAILURE'));
  state.rejectReads = false;
  assert.deepEqual(await store.listCustom(), [renamed]);
  for (let i = 0; i < 498; i++) await store.saveCustom(entry('org.example.app_' + i, '应用'));
  const inserts = await Promise.allSettled([store.saveCustom(b), store.saveCustom(c)]);
  assert.equal(inserts.filter(result => result.status === 'fulfilled').length, 1);
  assert.match(inserts.find(result => result.status === 'rejected').reason.message, /500/);
  await assert.rejects(store.saveCustom(entry(unknown, '不能新增')), /500/);
  await store.saveCustom(a);
  const full = await store.listCustom();
  assert.equal(full.length, 500);
  assert.deepEqual(full.find(app => app.bundleName === a.bundleName), a);
  await store.deleteCustom(a.bundleName);
  await store.saveCustom(entry(unknown, '空出一项'));
  assert.equal((await store.listCustom()).length, 500);
  assert.equal(state.cursors, 0);
  await store.close();
}

async function main() {
  const state = fixture();
  try {
    testParseAndFilter(state.api);
    const marks = testMarks();
    await testStorage(state);
    await testCustom(state);
    console.log('App catalog passed with ' + marks + ' mono SVGs, import, recovery and custom apps.');
  } finally {
    state.db.close();
  }
}
main().catch(error => { console.error(error); process.exitCode = 1; });
