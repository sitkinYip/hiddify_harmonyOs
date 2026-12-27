// Only synthetic IDs and an in-memory sandbox. No device or network access.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/settings/OwnerBindings.ets'), 'utf8');
const script = ts.transpileModule(source, {
  compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
}).outputText;

const dir = '/data/storage/el2/base/haps/entry/files';
const files = new Map();
const time = 1798439123123;
let now = time;
let deny = false, checks = 0, moved = 0;
const pathFor = (at = time, ext = 'pending') => dir + '/hdy-owner-' + at + '-' + 'b'.repeat(32) + '.' + ext;
const self = { name: 'com.sitkinyip.hiddify', uid: 10001, accessTokenId: 30001 };
const alpha = { bundleName: 'org.example.a', uid: 10002, accessTokenId: 30002 };
const beta = { bundleName: 'org.example.b', uid: 10003, accessTokenId: 30003 };
const snapshot = {
  version: 1, issuedAt: time, selfUid: self.uid, selfTokenId: self.accessTokenId, bindings: [alpha, beta]
};
const fileIo = {
  async listFile(folder) {
    assert.equal(folder, dir);
    return [...files.keys()].map(file => file.substring(dir.length + 1)).reverse();
  },
  async lstat(file) {
    const raw = files.get(file);
    return { size: Buffer.byteLength(raw), isFile: () => true };
  },
  async readText(file, options) {
    return files.get(file).slice(0, options.length);
  },
  async rename(src, dst) {
    assert.ok(files.has(src));
    assert.equal(dst, src.replace(/\.pending$/, '.json'));
    files.set(dst, files.get(src));
    files.delete(src);
    moved++;
  },
  async unlink(file) { assert.ok(files.delete(file)); }
};
const bundleManager = {
  BundleFlag: { GET_BUNDLE_INFO_WITH_APPLICATION: 1 },
  getBundleInfoForSelfSync(flag) { assert.equal(flag, 1); return { appInfo: self }; }
};
const abilityAccessCtrl = {
  GrantStatus: { PERMISSION_GRANTED: 0 },
  createAtManager() {
    return { checkAccessTokenSync(token, permission) {
      checks++;
      assert.equal(permission, 'ohos.permission.INTERNET');
      if (deny) throw Error('unavailable');
      return token === alpha.accessTokenId ? 0 : -1;
    } };
  }
};
const api = {};
const kits = { '@kit.CoreFileKit': { fileIo }, '@kit.AbilityKit': { abilityAccessCtrl, bundleManager } };
new Function('exports', 'require', 'Date', script)(api, name => kits[name], { now: () => now });
const { ownerBundle, ownerBindingsExpiry, loadOwnerBindings, OWNER_BINDING_TTL_MS: ttl } = api;
const load = () => loadOwnerBindings(dir);
const write = (value, at = time) => files.set(pathFor(at), JSON.stringify(value));

async function main() {
  assert.equal(ttl, 86400000);
  assert.equal(ownerBindingsExpiry([]), 0);
  // Ordinary catalogs, arbitrary file paths and URI inputs cannot create a binding.
  files.set(dir + '/hiddify-apps.json', JSON.stringify(snapshot));
  assert.deepEqual(await load(), []);
  write(snapshot);
  for (const outside of ['', 'file:///example', 'https://example.invalid/', dir + '/../files']) {
    assert.deepEqual(await loadOwnerBindings(outside), []);
  }
  const [ui, vpn] = await Promise.all([load(), load()]);
  assert.equal(moved, 1);
  assert.deepEqual(vpn, ui);
  assert.deepEqual(ui, [alpha, beta].map(item => ({ ...item, issuedAt: time })));
  assert.equal(ownerBindingsExpiry(ui), time + ttl);
  assert.equal(ownerBundle(ui, self.uid), '');
  assert.equal(ownerBundle(ui, -1), '');
  assert.equal(checks, 0);
  assert.equal(ownerBundle(ui, alpha.uid), alpha.bundleName);
  assert.equal(ownerBundle(ui, beta.uid), '');
  deny = true;
  assert.equal(ownerBundle(ui, alpha.uid), '');
  deny = false;
  assert.equal(checks, 3);
  now = time + ttl - 1;
  assert.equal(ownerBundle(vpn, alpha.uid), alpha.bundleName);
  now++;
  assert.equal(ownerBundle(vpn, alpha.uid), '');
  assert.deepEqual(await load(), []);
  assert.ok(!files.has(pathFor(time, 'json')));
  now = time - 1;
  write(snapshot);
  assert.deepEqual(await load(), []);
  assert.equal(ownerBundle(ui, alpha.uid), '');
  now = time;
  assert.deepEqual(await load(), ui);
  assert.ok(files.has(dir + '/hiddify-apps.json'));
  now++;
  const newer = { ...snapshot, issuedAt: now };
  for (const bad of [
    { version: 2 }, { issuedAt: time }, { selfUid: alpha.uid }, { selfTokenId: 123 },
    { bindings: undefined }, { bindings: 'invalid' }, { bindings: [null] },
    { bindings: Array(257).fill(alpha) },
    ...[ { uid: -1 }, { uid: 1.1 }, { uid: '15000' }, { uid: 2147483648 },
      { uid: self.uid }, { uid: alpha.uid }, { accessTokenId: 0 }, { accessTokenId: 4294967296 },
      { accessTokenId: alpha.accessTokenId }, { accessTokenId: self.accessTokenId },
      { bundleName: self.name }, { bundleName: alpha.bundleName }, { bundleName: 'bad/../name' }
    ].map(fields => ({ bindings: [alpha, { ...beta, ...fields }] }))
  ]) {
    write({ ...newer, ...bad }, now);
    assert.deepEqual(await load(), []);
  }
  for (const broken of ['{', '', ' '.repeat(65537)]) {
    files.set(pathFor(now), broken);
    assert.deepEqual(await load(), []);
  }
  assert.ok(files.has(pathFor(time, 'json')));
  assert.equal(moved, 2);
  write({ ...newer, bindings: [] }, now);
  assert.deepEqual(await load(), []);
  assert.equal(moved, 3);
  assert.ok(!files.has(pathFor(time, 'json')));
  assert.ok(files.has(dir + '/hiddify-apps.json'));
  console.log('Owner bindings passed: sandbox, concurrent publish, rejection, expiry, revocation and clear');
}
main().catch(error => { console.error(error); process.exitCode = 1; });
