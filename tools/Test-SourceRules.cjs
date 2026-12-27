// Exercise the actual ArkTS policy and snapshot reader using synthetic
// identities, an in-memory filesystem and a captured N-API callback.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));

const issuedAt = 1798439123123;
let now = issuedAt;
const dir = '/data/storage/el2/base/haps/entry/files';
const self = { name: 'com.sitkinyip.hiddify', uid: 10001, accessTokenId: 20001 };
const alpha = { bundleName: 'org.example.a', uid: 10002, accessTokenId: 20002 };
const beta = { bundleName: 'org.example.b', uid: 10003, accessTokenId: 20003 };
let snapshot = [];
const contents = () => JSON.stringify({
  version: 1, issuedAt, selfUid: self.uid, selfTokenId: self.accessTokenId, bindings: snapshot
});
const fileIo = {
  async listFile() { return ['hdy-owner-' + issuedAt + '-' + 'a'.repeat(32) + '.json']; },
  async lstat() { return { size: contents().length, isFile: () => true }; },
  async readText() { return contents(); }
};
const tokens = new Set([alpha.accessTokenId, beta.accessTokenId]);
const abilityAccessCtrl = {
  GrantStatus: { PERMISSION_GRANTED: 0 },
  createAtManager: () => ({
    checkAccessTokenSync: (id, name) => tokens.has(id) && name === 'ohos.permission.INTERNET' ? 0 : -1
  })
};
const bundleManager = {
  BundleFlag: { GET_BUNDLE_INFO_WITH_APPLICATION: 1 },
  getBundleInfoForSelfSync: () => ({ appInfo: self })
};

let uid = alpha.uid;
const lookups = [];
const connection = {
  ProtocolType: { PROTO_TYPE_TCP: 'tcp', PROTO_TYPE_UDP: 'udp' },
  getConnectOwnerUidSync(type, local, remote) {
    lookups.push({ type, local, remote });
    if (uid instanceof Error) throw uid;
    return uid;
  }
};
const registrations = [];
let canRegister = true;
let unregistered = 0;
const core = {
  registerOwnerFinder(fn) { registrations.push(fn); return canRegister; },
  unregisterOwnerFinder() { unregistered++; }
};
const modules = {
  '@kit.AbilityKit': { abilityAccessCtrl, bundleManager },
  '@kit.ArkTS': { process: { uid: self.uid } },
  '@kit.CoreFileKit': { fileIo },
  '@kit.NetworkKit': { connection },
  '@kit.PerformanceAnalysisKit': {},
  '@kit.BasicServicesKit': {},
  './VpnOwner': {},
  'libhiddify.so': { default: core }
};
function load(name) {
  if (modules[name]) return modules[name];
  const file = path.join(__dirname, '../entry/src/main/ets/vpn', name + '.ets');
  const script = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText;
  const api = {};
  new Function('exports', 'require', 'Date', script)(api, load, { now: () => now });
  return modules[name] = api;
}
const { SourceRules, ruleApplications } = load('./SourceRules');
const { OWNER_BINDING_TTL_MS: ttl } = load('../settings/OwnerBindings');
const { TUN_ADDRESS: v4, TUN_ADDRESS6: v6 } = load('./VpnChannel');
const sample = [6, v4, 43210, '192.0.2.174', 443];

function checkEndpoints(find) {
  for (const [local, remote, family] of [[v4, '192.0.2.174', 1], [v6, '2001:db8::174', 2]]) {
    for (const [protocol, type] of [[6, 'tcp'], [17, 'udp']]) {
      assert.equal(find(protocol, local, 1, remote, 65535), alpha.bundleName);
      assert.deepEqual(lookups.at(-1), {
        type, local: { address: local, family, port: 1 }, remote: { address: remote, family, port: 65535 }
      });
    }
  }
  const prior = lookups.length;
  for (const [index, values] of [
    [0, [-1, 0, 1, 58, '6']], [1, ['', '127.0.0.1', '172.19.0.2', '::1', v6]],
    [2, [-1, 0, 1.5, 65536, NaN]], [3, ['', '2001:db8::1']], [4, [0, 1.5, 65536, Infinity]]
  ]) {
    for (const value of values) {
      const tuple = sample.slice();
      tuple[index] = value;
      assert.equal(find(...tuple), '');
    }
  }
  assert.equal(lookups.length, prior, 'invalid tuples must not reach Network Kit');
}

async function main() {
  const names = ruleApplications([
    { enabled: true }, { enabled: false, packageNames: [beta.bundleName] },
    { enabled: true, packageNames: [alpha.bundleName] }, { enabled: true, packageNames: [alpha.bundleName] }
  ]);
  assert.deepEqual(names, [alpha.bundleName]);
  const rules = new SourceRules();
  assert.deepEqual(await rules.prepare(dir, names), []);
  assert.equal(rules.attach([]), false);
  assert.equal(registrations.length, 0);
  snapshot = [alpha, beta];
  assert.deepEqual(await rules.prepare(dir, []), []);
  assert.deepEqual(await rules.prepare(dir, [...names, 'org.example.missing']), []);
  tokens.delete(beta.accessTokenId);
  assert.deepEqual(await rules.prepare(dir, [...names, beta.bundleName]), []);
  const selected = await rules.prepare(dir, names);
  assert.deepEqual(selected, [{ ...alpha, issuedAt }]);
  tokens.add(beta.accessTokenId);

  canRegister = false;
  assert.equal(rules.attach(selected), false);
  const rejected = registrations.at(-1);
  rules.detach();
  assert.equal(unregistered, 0);
  canRegister = true;
  assert.equal(rules.attach(selected), true);
  const first = registrations.at(-1);
  assert.equal(rules.attach(selected), false);
  assert.equal(registrations.length, 2);
  checkEndpoints(first);
  for (const invalid of [-1, 1.5, NaN, 2147483648, undefined, new Error('unavailable')]) {
    uid = invalid;
    assert.equal(first(...sample), '');
  }
  uid = self.uid;
  assert.equal(first(...sample), '#self');
  uid = beta.uid;
  assert.equal(first(...sample), '#other');
  uid = alpha.uid;
  tokens.delete(alpha.accessTokenId);
  assert.equal(first(...sample), '#stale');
  tokens.add(alpha.accessTokenId);
  now = issuedAt + ttl - 1;
  assert.equal(first(...sample), alpha.bundleName);
  now++;
  assert.equal(first(...sample), '#stale');
  uid = beta.uid;
  assert.equal(first(...sample), '#other');
  rules.detach();
  rules.detach();
  assert.equal(unregistered, 1);
  assert.equal(first(...sample), '');
  assert.equal(rules.attach(selected), false);

  // Reattaching the same instance must not resurrect either old callback.
  now = issuedAt + 100;
  const next = await rules.prepare(dir, [beta.bundleName]);
  assert.equal(rules.attach(next), true);
  const second = registrations.at(-1);
  assert.equal(second(...sample), beta.bundleName);
  uid = alpha.uid;
  assert.equal(second(...sample), '#other');
  const prior = lookups.length;
  assert.equal(first(...sample), '', 'a retired callback must stay retired');
  assert.equal(rejected(...sample), '', 'a rejected callback must stay inactive');
  assert.equal(lookups.length, prior);
  rules.detach();
  assert.equal(unregistered, 2);
  console.log('Source rule ownership, tuple validation, expiration and registration lifecycle passed');
}

main().catch(error => { console.error(error); process.exitCode = 1; });
