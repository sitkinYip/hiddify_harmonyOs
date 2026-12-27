// After Use-DevEco.ps1: node tools/Test-BuiltinRules.cjs
// Isolated ArkTS module instances share in-memory SQLite and a simulated private
// file system. No network or device. Check S3 flags without emulating encryption.
const assert = require('node:assert/strict');
const { DatabaseSync } = require('node:sqlite');
const { randomUUID } = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
function compile(name) {
  const file = path.join(__dirname, '../entry/src/main/ets/settings', name + '.ets');
  const js = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText;
  return new Function('exports', 'require', 'Date', js);
}
const build = compile('BuiltinRules');
const buildFiles = compile('RuleFiles');
const settings = {};
compile('SettingsStore')(settings, () => ({}), Date);
const names = Object.fromEntries(settings.LIBRARY_GROUPS.map(group => [group, settings.libraryFiles(group)]));
const hour = 3600000;
const minute = 60000;
const automatic = { cnDirect: true, blockAds: true, ruleUpdateHours: 24 };
const revision = n => n.toString(16).padStart(40, '0') + '+' + 'b'.repeat(40);
const filename = (token, name) => '/test/rules/builtin-' + token + '-' + name;
const ctx = { filesDir: '/test', getApplicationContext: () => ctx };

function fixture() {
  const db = new DatabaseSync(':memory:');
  const files = new Map();
  const opened = new Set();
  const t = { now: 1700000000000, cursors: 0, opens: [], files, requests: [], revision: revision(1),
    writes: 0, updates: 0, dir: false, lost: 0 };
  class RdbPredicates {
    constructor(table) { this.table = table; this.cols = {}; }
    equalTo(key, value) { this.cols[key] = value; return this; }
  }
  const relationalStore = {
    SecurityLevel: { S3: 3 }, RdbPredicates,
    async getRdbStore(context, options) {
      assert.equal(context, ctx);
      t.opens.push(options);
      if (t.locked) throw Error('PRIVATE_STORAGE_ERROR');
      return {
        async executeSql(sql, args = []) {
          if (t.failInitialization && args[0] === 'ads') throw Error('PRIVATE_TABLE_ERROR');
          db.prepare(sql).run(...args);
        },
        async queryByStep(sql, args) {
          const statement = db.prepare(sql);
          statement.setReturnArrays(true);
          const values = statement.all(...args);
          let index = -1;
          t.cursors++;
          return {
            goToNextRow: () => ++index < values.length, getString: i => values[index][i], close() { t.cursors--; }
          };
        },
        async update({ payload }, where) {
          assert.equal(where.table, 'libraries');
          assert.deepEqual(Object.keys(where.cols).sort(), ['kind', 'payload']);
          if (++t.updates === t.rejectUpdate) throw Error('PRIVATE_SQL_ERROR');
          const result = db.prepare('UPDATE libraries SET payload=? WHERE kind=? AND payload=?')
            .run(payload, where.cols.kind, where.cols.payload);
          if (!result.changes) t.lost++;
          return result.changes;
        }
      };
    }
  };
  const fileIo = {
    OpenMode: { CREATE: 1, WRITE_ONLY: 2 },
    async access(name) { return name === '/test/rules' ? t.dir : files.has(name); },
    async mkdir(name, recursive) { assert.equal(name, '/test/rules'); assert.ok(recursive); t.dir = true; },
    async open(name, mode) {
      assert.equal(mode, 3);
      assert.match(name, /^\/test\/rules\/builtin-.*\.srs\..*\.tmp$/);
      assert.ok(!files.has(name));
      opened.add(name);
      files.set(name, Buffer.alloc(0));
      return { fd: name };
    },
    async write(fd, data) {
      assert.ok(opened.has(fd));
      if (++t.writes === t.rejectWrite) throw Error('PRIVATE_DISK_ERROR');
      files.set(fd, Buffer.from(data));
      return data.byteLength;
    },
    async fsync(fd) { assert.ok(opened.has(fd)); },
    async close(file) { assert.ok(opened.delete(file.fd)); },
    async rename(from, to) {
      assert.ok(!opened.has(from));
      assert.ok(!files.has(to));
      files.set(to, files.get(from));
      files.delete(from);
      if (t.afterRename) t.afterRename();
    },
    async stat(file) {
      if (!files.has(file)) throw Error('FILE_NOT_FOUND');
      return { isFile: () => true, size: files.get(file).length };
    },
    async unlink(file) { files.delete(file); }
  };
  async function downloadRules(group, previous) {
    const next = t.revision;
    t.requests.push({ group, previous });
    if (t.wait) await t.wait;
    if (t.fail) throw Error('规则库下载失败');
    if (t.override) return t.override;
    const files = next === previous ? [] : names[group].map((name, index) => ({
      name, data: new Uint8Array([83, 82, 83, 1, index, ...new Array(index).fill(42)]).buffer
    }));
    return { revision: next, files };
  }
  const ruleFiles = {};
  const kits = {
    './SettingsStore': {...settings, databaseName: async (ctx, name) => name},
    '@kit.ArkData': { relationalStore }, '@kit.ArkTS': { util: { generateRandomUUID: randomUUID } },
    '@kit.CoreFileKit': { fileIo }, './RuleFiles': ruleFiles, './RuleDownload': { downloadRules }
  };
  const use = name => kits[name];
  const clock = { now: () => t.now };
  buildFiles(ruleFiles, use, clock);
  t.instance = () => {
    const api = {};
    build(api, use, clock);
    return api;
  };
  t.api = t.instance();
  t.status = group => t.api.libraryStatus(ctx, group);
  t.update = (group, auto, stopped) => t.api.updateLibrary(ctx, group, auto, stopped);
  t.replace = (group, state) => db.prepare('UPDATE libraries SET payload=? WHERE kind=?')
    .run(JSON.stringify(state), group);
  t.checkGeneration = (group, token, exists) => {
    assert.ok(token);
    for (const name of names[group]) assert.equal(files.has(filename(token, name)), exists, name);
  };
  t.done = () => {
    assert.equal(t.cursors, 0);
    assert.equal(opened.size, 0);
    assert.ok(![...files.keys()].some(name => name.endsWith('.tmp')));
    for (const opts of t.opens) assert.deepEqual(opts, { name: 'rule-library.db', securityLevel: 3, encrypt: true });
    db.close();
  };
  return t;
}

async function scheduling() {
  const t = fixture();
  const api = t.api;
  const start = await t.status('cn');
  assert.deepEqual(start, api.emptyStatus());
  assert.deepEqual(await t.status('ads'), start);
  assert.equal(t.opens.length, 1);
  assert.ok(api.isLibraryDue('cn', { cnDirect: true }, start, t.now));
  assert.equal(await t.update('cn', { ...automatic, cnDirect: false }), '');
  assert.equal(await t.update('ads', { ...automatic, blockAds: false }), '');
  assert.equal(await t.update('cn', { ...automatic, ruleUpdateHours: 0 }), '');
  assert.equal(t.requests.length, 0);
  assert.equal(await t.update('cn', automatic), '已更新');
  const cn = await t.status('cn');
  assert.deepEqual(cn.sizes, [5, 6, 7]);
  assert.equal(cn.checked, t.now);
  assert.equal(cn.installed, t.now);
  assert.equal(cn.owner, '');
  assert.equal(cn.revision, revision(1));
  assert.equal(api.isLibraryDue('cn', { cnDirect: true }, cn, t.now + 120 * hour - 1), false);
  assert.equal(api.isLibraryDue('cn', { cnDirect: true }, cn, t.now + 120 * hour), true);
  assert.ok(api.isLibraryDue('cn', automatic, cn, t.now - 1));
  t.now += 24 * hour - 1;
  assert.equal(await t.update('cn', automatic), '');
  assert.equal(t.requests.length, 1);
  t.now++;
  assert.equal(await t.update('cn', automatic), '已是最新');
  const checked = await t.status('cn');
  assert.equal(checked.installed, cn.installed);
  assert.equal(checked.checked, t.now);
  assert.equal(checked.generation, cn.generation);
  assert.equal(t.requests[1].previous, cn.revision);
  assert.equal(t.writes, 3);
  assert.equal(await t.update('ads', automatic), '已更新');
  const ads = await t.status('ads');
  assert.deepEqual(ads.sizes, [5, 6, 7, 8, 9, 10, 11]);
  assert.deepEqual(await t.instance().ruleVersions(ctx, automatic),
    { cnRevision: cn.generation, adsRevision: ads.generation });
  assert.deepEqual(await api.ruleVersions(ctx, { blockAds: true }), { cnRevision: '', adsRevision: ads.generation });
  assert.deepEqual(await api.ruleVersions(ctx, {}), { cnRevision: '', adsRevision: '' });
  assert.equal(t.opens.length, 2);
  t.done();
  console.log('PASS due time boundary, defaults, clock rollback, disabled groups, no-op update and cross-process state');
}

async function rollback() {
  const t = fixture();
  await t.update('cn');
  const first = await t.status('cn');
  t.now += 24 * hour;
  t.fail = true;
  await assert.rejects(t.update('cn', automatic), /下载失败/);
  const failed = await t.status('cn');
  assert.equal(failed.generation, first.generation);
  assert.equal(failed.checked, first.checked);
  assert.equal(failed.attempted, t.now);
  assert.equal(failed.owner, '');
  assert.match(failed.failure, /下载失败/);
  t.now += 30 * minute - 1;
  assert.equal(await t.update('cn', automatic), '');
  t.fail = false;
  t.now++;
  assert.equal(await t.update('cn', automatic), '已是最新');
  assert.equal((await t.status('cn')).failure, '');
  t.revision = revision(2);
  t.now++;
  for (const bad of [
    { revision: 'bad', files: names.cn.map(name => ({ name, data: new ArrayBuffer(5) })) },
    { revision: revision(2), files: [] },
    { revision: revision(2), files: [{ name: names.cn[0], data: new ArrayBuffer(5) }] },
    { revision: revision(2), files: names.cn.map((name, i) => ({ name, data: new ArrayBuffer(i === 1 ? 0 : 5) })) },
    { revision: revision(2), files: names.cn.map((name, i) => ({ name: i === 2 ? '../file.srs' : name,
      data: new ArrayBuffer(5) })) }
  ]) {
    t.override = bad;
    await assert.rejects(t.update('cn'));
    assert.equal((await t.status('cn')).generation, first.generation);
    assert.equal(t.files.size, 3);
  }
  t.override = undefined;
  t.rejectWrite = t.writes + 2;
  await assert.rejects(t.update('cn'), /存储/);
  assert.equal(t.files.size, 3);
  t.rejectUpdate = t.updates + 2;
  await assert.rejects(t.update('cn'), /存储/);
  t.checkGeneration('cn', first.generation, true);
  assert.equal(t.files.size, 3);
  assert.equal((await t.status('cn')).owner, '');
  assert.equal(await t.update('cn'), '已更新');
  const second = await t.status('cn');
  assert.equal(second.previous, first.generation);
  t.checkGeneration('cn', first.generation, true);
  t.checkGeneration('cn', second.generation, true);
  t.revision = revision(3);
  assert.equal(await t.update('cn'), '已更新');
  const third = await t.status('cn');
  assert.equal(third.previous, second.generation);
  t.checkGeneration('cn', first.generation, false);
  t.checkGeneration('cn', second.generation, true);
  t.checkGeneration('cn', third.generation, true);
  t.done();
  console.log('PASS failure backoff, incomplete or misnamed files, disk and SQL rollback, one prior generation kept');
}

async function race() {
  const t = fixture();
  const other = t.instance();
  await Promise.all([t.status('cn'), other.libraryStatus(ctx, 'cn')]);
  const results = await Promise.allSettled([t.update('cn'), other.updateLibrary(ctx, 'cn')]);
  assert.equal(results.filter(x => x.value === '已更新').length, 1);
  assert.equal(t.requests.length, 1);
  assert.equal(t.lost, 1);
  assert.equal(t.files.size, 3);
  t.revision = revision(2);
  let resume;
  t.wait = new Promise(resolve => { resume = resolve; });
  const pending = t.update('cn');
  await new Promise(resolve => setImmediate(resolve));
  const lock = await t.status('cn');
  assert.ok(t.api.isUpdating(lock, t.now + 5 * minute - 1));
  assert.equal(t.api.isUpdating(lock, t.now + 5 * minute), false);
  assert.equal(await other.updateLibrary(ctx, 'cn'), '正在更新');
  assert.equal(t.requests.length, 2);
  t.files.set(filename(lock.owner, names.cn[0]), Buffer.from('stale'));
  t.wait = undefined;
  t.now += 5 * minute;
  t.revision = revision(3);
  assert.equal(await other.updateLibrary(ctx, 'cn'), '已更新');
  const winner = await t.status('cn');
  assert.equal(winner.revision, t.revision);
  t.checkGeneration('cn', lock.owner, false);
  resume();
  await assert.rejects(pending, /更新已结束/);
  t.checkGeneration('cn', lock.owner, false);
  assert.deepEqual(await t.status('cn'), winner);
  assert.equal(t.files.size, 6);

  t.revision = revision(4);
  let stopped = false;
  t.afterRename = () => { stopped = true; };
  await assert.rejects(t.update('cn', undefined, () => stopped), /暂停/);
  assert.equal((await t.status('cn')).generation, winner.generation);
  assert.equal(t.files.size, 6);
  const before = t.requests.length;
  await t.update('cn', automatic, () => true);
  assert.equal(t.requests.length, before);
  t.done();
  console.log('PASS competing claims, lock expiry, late process cannot overwrite winner, stop during staging');
}

async function cancellation() {
  const t = fixture();
  await t.update('ads', automatic);
  const old = await t.status('ads');
  t.revision = revision(2);
  t.now += 24 * hour;
  let stop = false;
  let resume;
  t.wait = new Promise(resolve => { resume = resolve; });
  const pending = t.update('ads', automatic, () => stop);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(t.requests.length, 2);
  stop = true;
  resume();
  await assert.rejects(pending, /更新已暂停/);
  const paused = await t.status('ads');
  assert.equal(paused.owner, '');
  assert.equal(paused.failure, '更新已暂停');
  assert.equal(paused.attempted, old.attempted);
  assert.equal(paused.checked, old.checked);
  assert.equal(paused.generation, old.generation);
  assert.ok(t.api.isLibraryDue('ads', automatic, paused, t.now));
  assert.equal(t.writes, names.ads.length);
  t.wait = undefined;
  assert.equal(await t.update('ads', automatic), '已更新');
  assert.equal(t.requests.length, 3);
  assert.equal((await t.status('ads')).revision, t.revision);
  t.done();
  console.log('PASS cancellation releases the lock, preserves the last attempt and permits immediate automatic retry');
}

async function regionalLibraries() {
  const t = fixture();
  await t.update('ads');
  const ads = await t.status('ads');
  t.replace('ads', {...ads, sizes: ads.sizes.slice(0,2)});
  assert.equal((await t.status('ads')).generation,'');
  assert.equal((await t.api.ruleVersions(ctx, automatic)).adsRevision,'');
  assert.equal(await t.update('ads',automatic),'已更新');
  assert.equal(t.requests.at(-1).previous,'');
  assert.equal((await t.status('ads')).sizes.length,7);
  const live = {...automatic,blockAds:false,routeRegion:'ru',systemDirect:true,
    rules:[{enabled:true,ruleSets:['geoip-br.srs']}]};
  assert.equal(await t.update('cn', live),'');
  const versions = {};
  for (const key of ['ru','system','br']) {
    assert.equal(await t.update(key, live),'已更新');
    versions[key] = (await t.status(key)).generation;
  }
  assert.deepEqual(await t.api.ruleVersions(ctx, live), {cnRevision:'',adsRevision:'',libraryRevisions:versions});
  t.done();
  console.log('PASS old ad cache fallback, custom built-in references and independent regional revisions');
}

async function recovery() {
  const t = fixture();
  t.locked = true;
  assert.deepEqual(await t.api.ruleVersions(ctx, automatic), { cnRevision: '', adsRevision: '' });
  await assert.rejects(t.status('cn'), /存储/);
  t.locked = false;
  t.failInitialization = true;
  await assert.rejects(t.status('ads'), error => {
    assert.match(error.message, /存储/);
    assert.doesNotMatch(error.message, /PRIVATE_TABLE_ERROR/);
    return true;
  });
  t.failInitialization = false;
  await t.update('cn');
  await t.update('ads');
  const old = await t.status('cn');
  const ads = await t.status('ads');
  t.replace('cn', { ...old, generation: '../invalid' });
  await assert.rejects(t.status('cn'), /存储/);
  assert.deepEqual(await t.api.ruleVersions(ctx, automatic), { cnRevision: '', adsRevision: ads.generation });
  t.replace('cn', old);
  const damaged = filename(old.generation, names.cn[1]);
  t.files.set(damaged, Buffer.alloc(1));
  assert.equal((await t.status('cn')).generation, '');
  t.files.delete(damaged);
  const fallback = await t.status('cn');
  assert.equal(fallback.generation, '');
  assert.equal(fallback.checked, 0);
  assert.match(fallback.failure, /不完整/);
  assert.deepEqual(await t.api.ruleVersions(ctx, automatic), { cnRevision: '', adsRevision: ads.generation });
  t.now += minute;
  assert.equal(await t.update('cn', { ...automatic, ruleUpdateHours: 0 }), '');
  assert.equal(await t.update('cn', { ...automatic, cnDirect: false }), '');
  t.fail = true;
  await assert.rejects(t.update('cn', automatic), /下载失败/);
  assert.equal(t.requests.at(-1).previous, '');
  const calls = t.requests.length;
  t.fail = false;
  t.now += 30 * minute - 1;
  assert.equal(await t.update('cn', automatic), '');
  assert.equal(t.requests.length, calls);
  t.now++;
  assert.equal(await t.update('cn', automatic), '已更新');
  assert.equal(t.requests.at(-1).previous, '');
  const restored = await t.status('cn');
  assert.equal(restored.revision, old.revision);
  assert.notEqual(restored.generation, old.generation);
  assert.equal(restored.failure, '');
  t.checkGeneration('cn', restored.generation, true);
  t.checkGeneration('ads', ads.generation, true);
  t.done();
  console.log('PASS storage unavailable, malformed state, size and missing-file fallback, bounded retry, whole-group repair');
}

(async () => {
  await scheduling();
  await rollback();
  await race();
  await cancellation();
  await regionalLibraries();
  await recovery();
})().catch(error => { console.error(error); process.exitCode = 1; });
