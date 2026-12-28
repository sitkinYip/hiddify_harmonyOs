// Run after Use-DevEco.ps1. The UI and VPN extension share a synthetic
// filesystem, but their ArkTS module instances and PIDs are independent.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const dir = '/private';
const session = '10000000-0000-4000-8000-000000000001';
const next = '10000000-0000-4000-8000-000000000002';
const bundle = 'com.sitkinyip.hiddify';
const ui = { pid: 123, processName: bundle };
const vpn = { pid: 456, processName: bundle + ':vpn' };
const files = new Map();
const fileIo = {
  OpenMode: { CREATE: 1, TRUNC: 2, WRITE_ONLY: 4 },
  openSync(name) { files.set(name, ''); return { fd: name }; },
  writeSync(name, value) { files.set(name, value); return value.length; },
  closeSync() {},
  readTextSync(name) {
    if (!files.has(name)) throw Error('No marker');
    return files.get(name);
  },
  unlinkSync(name) { files.delete(name); },
  truncateSync(name) { if (files.has(name)) files.set(name, ''); }
};
const appManager = { getRunningProcessInformation: async () => [ui, vpn] };
function compile(name) {
  const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/vpn', name + '.ets'), 'utf8');
  return new Function('exports', 'require', ts.transpileModule(source, {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText);
}
const channel = {};
compile('VpnChannel')(channel, () => ({}));
const load = compile('VpnLiveness');
function instance(process) {
  const api = {};
  const kits = { '@kit.AbilityKit': { appManager }, '@kit.ArkTS': { process },
    '@kit.CoreFileKit': { fileIo }, './VpnChannel': channel };
  load(api, id => kits[id]);
  return api;
}
async function main() {
  const { markVpnLive: mark, clearVpnLive: clear } = instance(vpn);
  const { inspectVpn: inspect, observedVpnFault, VpnPresence: { Alive, Absent, Unknown } } = instance(ui);
  const expect = async (expected, rows = [ui, vpn], id = session) => {
    appManager.getRunningProcessInformation = async () => rows;
    assert.equal(await inspect(dir, id, bundle), expected);
  };
  await expect(Unknown);
  for (const id of ['', '../escape']) mark(dir, id, vpn.pid);
  for (const pid of [0, -1, NaN, 0.5, 2147483648]) mark(dir, session, pid);
  assert.equal(files.size, 0);
  mark(dir, session, vpn.pid);
  await expect(Unknown, [ui]); // The extension has never been visible.
  assert.equal(observedVpnFault(vpn.pid, Date.now()), false);
  await expect(Alive);
  assert.equal(observedVpnFault(vpn.pid, Date.now()), true);
  assert.equal(observedVpnFault(vpn.pid, Date.now() - 60000), false);
  assert.equal(observedVpnFault(ui.pid, Date.now()), false);
  await expect(Unknown, []);
  await expect(Unknown, [vpn]);
  await expect(Unknown, [{ ...ui, processName: bundle + ':other' }]);
  await expect(Absent, [ui]);
  await expect(Absent, [ui]);
  assert.equal(await instance(ui).inspectVpn(dir, session, bundle), Unknown);
  await expect(Unknown, [ui, { ...vpn, pid: 777 }]); // Replacement.
  await expect(Unknown, [ui]);
  await expect(Alive);
  await expect(Unknown, [ui, { ...vpn, processName: 'other' }]); // Recycled PID.
  await expect(Unknown, [ui, vpn, { ...vpn, pid: 999 }]);
  await expect(Alive);
  appManager.getRunningProcessInformation = async () => { throw Error('Unavailable'); };
  assert.equal(await inspect(dir, session, bundle), Unknown);
  let resume;
  const pause = () => {
    appManager.getRunningProcessInformation = () => new Promise(resolve => { resume = resolve; });
    return inspect(dir, session, bundle);
  };
  const stale = pause();
  mark(dir, next, vpn.pid);
  await expect(Alive, [ui, vpn], next);
  resume([ui, vpn]);
  assert.equal(await stale, Unknown);
  clear(dir, session);
  await expect(Absent, [ui], next);
  await expect(Unknown, [ui], session);
  clear(dir, next);
  mark(dir, session, vpn.pid);
  await expect(Alive);
  const revoked = pause();
  clear(dir, session);
  resume([ui]);
  assert.equal(await revoked, Unknown);
  mark(dir, session, vpn.pid);
  const replaced = pause();
  mark(dir, session, 777);
  resume([ui]);
  assert.equal(await replaced, Unknown);
  await expect(Unknown, [ui]);
  fileIo.unlinkSync = () => { throw Error('Directory read only'); };
  clear(dir, session);
  await expect(Unknown);
  fileIo.writeSync = (name, value) => { files.set(name, value.slice(0, -1)); return value.length - 1; };
  mark(dir, session, vpn.pid);
  await expect(Unknown);
  fileIo.openSync = () => { throw Error('Storage unavailable'); };
  mark(dir, next, vpn.pid);
  await expect(Unknown, [ui, vpn], next);
  console.log('PASS VPN liveness: observed PID, replacement, stale sessions, revocation and storage faults');
}
main().catch(error => { console.error(error); process.exitCode = 1; });
