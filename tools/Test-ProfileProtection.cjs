// Use-DevEco.ps1 first. Tests only generated text and an in-memory fake of
// the async bridge. Native interop is exercised by Test-Loopback.ps1.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const source = file => fs.readFileSync(path.join(__dirname, '../entry/src/main/ets', file + '.ets'), 'utf8');
const compile = text => ts.transpileModule(text, {
  compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
}).outputText;
let requests = [], enabled = false;
const kits = {
  'libhiddify.so': { default: {
    command: async json => {
      const command = JSON.parse(json);
      requests.push(command);
      if (command.op === 'profileKey') {
        return JSON.stringify({code:0,share:{kind:'key',issue:{stage:5,code:12000003,extra:'private'}}});
      }
      if (command.content === 'damaged') throw Error('native detail must be redacted');
      const options = JSON.parse(command.settings);
      if (options.hwid === 'fixture' || options.password === 'fixture') {
        return JSON.stringify({code: 0,share:{kind:'decoded',text:'LOCAL'}});
      }
      return JSON.stringify({code: 0,share:{kind:options.password ? 'wrong' : 'password'}});
    }
  }},
  '../settings/SettingsStore': {loadIdentity: async () => ({enabled,seed:'fixture'})}
};
const report = {};
new Function('exports',compile(source('profiles/ProfileReport')))(report);
kits['./ProfileReport'] = report;
const api = {};
new Function('exports','require',compile(source('profiles/ProfileProtection')))(api, id => kits[id]);
const panel = source('components/HdyShareOptions');
const methods = ['schedule','encode','measure'].map(name => {
  const match = panel.match(new RegExp('^  private (?:async )?' + name + '\\([\\s\\S]*?^  }', 'm'));
  assert.ok(match,name);
  return match[0];
});
const actions = {};
let queue = [], timer = 0;
const tasks = [];
new Function('exports','protectCommand','validRecipient','miniCarrier','smsParts','setTimeout','clearTimeout',
  compile('export class Panel {\n' + methods.join('\n') + '\n}'))(actions,
  (op,source,options) => new Promise(resolve => tasks.push({source,options,resolve})),
  api.validRecipient,api.miniCarrier,api.smsParts,cb => {queue.push(cb);return ++timer;}, () => {});
async function main() {
  for (const text of ['https://example.invalid/', 'socks://127.0.0.1:1080', '{"outbounds":[]}', 'proxies:\n - x']) {
    assert.equal((await api.receiveShare({},text)).kind,'plain');
  }
  assert.equal(requests.length,0);
  await assert.rejects(api.receiveShare({},'locked'),e => report.profileChallenge(e) === 'unlock' &&
    e.kind === report.ProfileAccess.Password && /解锁密码/.test(e.message));
  await assert.rejects(api.receiveShare({},'locked','bad'),e => report.profileChallenge(e) === 'unlock' &&
    e.kind === report.ProfileAccess.WrongPassword && /解锁失败/.test(e.message));
  assert.ok(requests.every(q=>!JSON.parse(q.settings).hwid));
  enabled = true;
  assert.equal((await api.receiveShare({},'locked')).text,'LOCAL');
  await assert.rejects(api.receiveShare({},'damaged'),e=>e.message==='无法处理受保护的配置');
  await assert.rejects(api.protectCommand('profileKey',''),e=>e.message==='5/12000003');
  assert.equal(api.smsParts('a'.repeat(160)),1);
  assert.equal(api.smsParts('a'.repeat(159)+'^'),2);
  assert.equal(api.smsParts('字'.repeat(71)),2);
  assert.equal(api.miniCarrier(' 前 ',' 后 '),'前 {} 后');
  assert.equal(api.miniCarrier('',''),'');
  assert.ok(!api.validRecipient(''));
  assert.ok(!api.validRecipient('https://example.invalid/'));
  assert.ok(api.validRecipient('A'.repeat(43)));
  console.log('PASS receipt gates, opt-in identity, safe errors, carrier, public key and SMS lengths');

  const ui = Object.assign(new actions.Panel(), {
    receiver:'device', opening:'any', lock:'none', method:'letters', lang:'zh',
    generation:0, result:'',content:'test',onResult(text){this.result=text}
  });
  ui.schedule();queue.shift()();
  assert.equal(tasks.length,1);
  ui.opening='password';ui.openPassword='fixture';
  ui.schedule(true);queue.shift()();
  assert.equal(ui.result,'');
  assert.equal(tasks[1].options.opening,'fixture');
  tasks[1].resolve({text:'restricted'});await Promise.resolve();
  assert.equal(ui.result,'restricted');
  tasks[0].resolve({text:'stale'});await Promise.resolve();
  assert.equal(ui.result,'restricted');
  ui.openPassword='';ui.schedule(true);
  assert.equal(ui.result,'');queue.shift()();
  assert.match(ui.errorText,/打开密码/);
  assert.equal(tasks.length,2);
  ui.opening='any';ui.method='plain';
  ui.schedule();queue.shift()();
  assert.equal(ui.result,'');
  assert.equal(tasks.length,2);
  console.log('PASS new passwords invalidate previous QR immediately; stale jobs cannot restore it');
}
main().catch(error=>{console.error(error);process.exitCode=1;});
