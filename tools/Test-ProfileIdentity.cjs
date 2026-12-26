// Run after Use-DevEco.ps1. Exercise only synthetic identities and local standard libraries.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { createHmac } = require('node:crypto');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const code = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/profiles/ProfileIdentity.ets'), 'utf8');
const js = ts.transpileModule(code, {
  compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
}).outputText;
const service = {};
const base = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ'.slice(0, 24);
let identity = { enabled: false, perHost: true, seed: '' };
let allow = true, fail = false, reads = 0, random = 0;
const kits = {
  '../settings/SettingsStore': { loadIdentity: async () => { ++reads; return identity; } },
  '@kit.ArkTS': {
    util: { TextEncoder: { create: () => ({ encodeInto: text => new TextEncoder().encode(text) }) } },
    url: { URL: { parseURL: input => new URL(input) } }
  },
  'libhiddify.so': { default: {
    async seed() { ++random; return allow ? base : ''; },
    async hostID(key, host) {
      if (!allow) return '';
      if (fail) throw Error('SYNTHETIC_SECRET');
      return createHmac('sha256',key).update(host).digest('hex').slice(0,32);
    }
  } }
};
new Function('exports', 'require', 'canIUse', js)(service, k => kits[k], () => allow);
const forUrl = source => service.subscriptionHwid({}, source);
const expected = host => createHmac('sha256', base).update(host).digest('hex').slice(0, 32);
async function test() {
  assert.equal(await forUrl('http://first.invalid/config'), '');
  assert.equal(await forUrl('vless://test.invalid'), '');
  assert.equal(reads, 0);
  assert.equal(await forUrl('https://first.invalid/'), '');
  assert.equal(random, 0);
  assert.equal(await service.makeSubscriptionSeed(), base);
  assert.equal(random, 1);
  console.log('PASS default off, secure-only and explicit 24-character generation');

  identity = { enabled: true, perHost: true, seed: base };
  const id = await forUrl('https://FIRST.invalid:8443/path?t=1');
  assert.equal(id, expected('first.invalid'));
  assert.equal(id, await forUrl('https://first.invalid/other'));
  assert.notEqual(id, await forUrl('https://second.invalid/'));
  assert.equal(await forUrl('https://[2001:db8::1]:8443/path'), expected('2001:db8::1'));
  console.log('PASS per-domain compatibility, lower case, ports, paths and IPv6');

  fail = true;
  await assert.rejects(forUrl('https://first.invalid'), { message: '无法生成此域名的设备标识' });
  fail = false;
  allow = false;
  await assert.rejects(forUrl('https://first.invalid'), /无法生成/);
  await assert.rejects(service.makeSubscriptionSeed(), /生成设备标识/);
  identity.perHost = false;
  assert.equal(await forUrl('https://first.invalid/'), base);
  assert.equal(await forUrl('http://first.invalid/'), '');
  await assert.rejects(forUrl('https://user@first.invalid/'), /域名/);
  console.log('PASS fail closed on native error and explicit same-ID mode');
}
test().catch(error => { console.error(error); process.exitCode = 1; });
