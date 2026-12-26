// Synthetic route decisions and private IPC. No real network, device or configuration.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const base = path.resolve(__dirname, '../entry/src/main/ets/vpn');
const calls = [];
const sample = {
  destination: '192.0.2.123:443', inbound: 'vpn', addresses: ['192.0.2.123'], dnsFailure: '',
  servers: ['remote (https)'], dnsRules: [], rule: '', chain: ['proxy', 'node:1'], rejection: '', hijack: false
};
let reply = { code: 0, route: {...sample, secret: 'private'} };
const modules = {
  '@kit.AbilityKit': {}, '@kit.NetworkKit': {}, '@kit.ArkTS': {},
  '../profiles/NodeDiagnostics': {SITE_IDS: []}, '../settings/SettingsStore': {},
  'libhiddify.so': { default: { async command(text) {
    calls.push(JSON.parse(text));
    return JSON.stringify(reply);
  } } }
};
function load(name) {
  if (modules[name]) return modules[name];
  const js = ts.transpileModule(fs.readFileSync(path.resolve(base, name + '.ets'), 'utf8'), {
    compilerOptions: {target:ts.ScriptTarget.ES2021, module:ts.ModuleKind.CommonJS}
  }).outputText;
  const exports = {};
  new Function('exports', 'require', js)(exports, load);
  modules[name] = exports;
  return exports;
}
const logic = load('./RouteProbe');
const diag = new (load('./Diagnostics').Diagnostics)();
const run = async query => JSON.parse(await diag.execute(JSON.stringify(query), 2, false));
(async () => {
  for (const bad of ['', ' ', 'https://private@server.invalid', 'http://', 'user@host',
    'domain.invalid?q=token', '/path', 'foo bar', 'abc\n123']) {
    assert.equal(logic.routeTarget(bad), '', bad);
  }
  assert.equal(logic.routeTarget('https://host.invalid:8443/path?token=private#more'), 'https://host.invalid:8443');
  assert.equal(logic.searchFilter('https://host.invalid:8443/path?token=private'), 'host.invalid:8443');
  assert.equal(logic.searchFilter('token or node'), 'token or node');
  for (const good of ['server.invalid', 'https://例子.测试', '127.0.0.1:53', '[2001:db8::1]:8080', '2001:db8::a']) {
    assert.equal(logic.routeTarget(good), good);
  }
  console.log('PASS IPv4, IPv6, Unicode domains, bare ports, URL path and credentials omitted');
  const app = 'org.test.example';
  const self = 'org.test.self';
  for (const mode of ['include','exclude','all']) {
    assert.equal(logic.bypassesVpn('', mode, [], self), false);
    assert.equal(logic.bypassesVpn(self, mode, [self], self), false);
    assert.equal(logic.bypassesVpn(app, mode, [app], self), mode === 'exclude');
    assert.equal(logic.bypassesVpn(app, mode, [], self), mode === 'include');
  }
  assert.equal(logic.routeProcess('com.example.test_2'), true);
  assert.equal(logic.routeProcess('/tmp/file'), false);
  console.log('PASS source package syntax, app inclusion/exclusion, self and unknown sources');
  const query = { op: 'routeTest', target: 'https://server.invalid/path?secret=private' };
  const expected = { op: 'routeTest', target: 'https://server.invalid', network: 'tcp', port: 0, process: '' };
  for (const bad of [{target:'x\ny'}, {network:'raw'}, {process:'private'}, {target:3}, {port:-1},
      {port:1.5}, {port:65536}, {process:[]}, {network:true}]) {
    assert.equal((await run({...query,...bad})).code,20);
  }
  assert.equal(calls.length, 0);
  assert.deepEqual(await run({...query,content:'private',query:'private'}), {code:0,route:sample});
  assert.deepEqual(calls.at(-1),expected);
  await run({...query,network:'udp',process:app,port:53});
  assert.deepEqual(calls.at(-1),{...expected,network:'udp',process:app,port:53});
  reply = {code:0,route:{...sample,chain:[],hijack:true}};
  assert.equal((await run(query)).route.hijack,true);
  reply = {code:0,route:{...sample,chain:[],rejection:'reject'}};
  assert.equal((await run(query)).route.rejection,'reject');
  for (const broken of [{destination:[]},{chain:[]},{dnsRules:new Array(33).fill('a')},{servers:[true]}]) {
    reply = {code:0,route:{...sample,...broken}};
    assert.equal((await run(query)).code,20);
  }
  reply = {code:19,message:'private'};
  assert.deepEqual(await run(query),{code:19});
  console.log('PASS bounded route IPC, network and process forwarding, hijack, rejection and malformed data');
  for (const op of ['directStart', 'directStatus', 'directCancel']) {
    reply = {code:0,direct:'{"done":true}',secret:'private',route:sample};
    assert.deepEqual(await run({op,target:'private.invalid',query:'private',port:443,process:app}),
      {code:0,direct:'{"done":true}'});
    assert.deepEqual(calls.at(-1),{op});
  }
  const before = calls.length;
  for (const op of ['networkCheck','leakCheck','torrentCheck','checkStatus','checkCancel']) {
    assert.equal((await run({op})).code,20);
  }
  assert.equal(calls.length,before);
  console.log('PASS direct baseline has no configurable destination and UI-only check operations cannot run in VPN');
})().catch(err => {
  console.error(err);
  process.exitCode = 1;
});
