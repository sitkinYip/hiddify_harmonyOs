// Run with the DevEco environment. No phone, files from a device or clipboard are used.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const journal = {};
const code = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/profiles/Journal.ets'), 'utf8');
new Function('exports', ts.transpileModule(code, {
  compilerOptions: {target:ts.ScriptTarget.ES2021, module:ts.ModuleKind.CommonJS}
}).outputText)(journal);
const setup = journal.defaultLogs();
const logs = Array.from({length: 5200}, (_, i) =>
  journal.normalizeLog({at: i+1, source:i%4, level:i%6, message:'sample '+i}));
const event = {id: 1, at: 5201, source: 1, message:'private-fixture', level:4, kind:7};
for (const capacity of [1000,2500,5000]) {
  const view = journal.combinedLogs([event], logs, {...setup,capacity});
  assert.equal(view.length, capacity);
  assert.equal(view[0], event);
  assert.ok(view.every((v,i) => !i || v.at < view[i-1].at));
  assert.deepEqual(journal.filterLogs(view,{...setup,source:1},''),[event]);
  assert.equal(journal.filterLogs(view,setup,'Sample 5199').length,1);
  assert.ok(journal.filterLogs(view,{...setup,level:3,source:3},'sing-box').every(row=>
    row.level>=3 && row.source===3));
}
assert.deepEqual(journal.combinedLogs([event],logs,{...setup,since:5201}),[]);
assert.equal(journal.exitLabel(9),'');
assert.equal(journal.exitLabel(8),'');
assert.ok(journal.exitLabel(3) && journal.exitLabel(4) && journal.exitLabel(5) && journal.exitLabel(11));
assert.equal(journal.appKind('VPN 连接失败'),7);
assert.deepEqual(JSON.parse(journal.appReport([event])),[{at:5201,level:4,kind:7}]);
assert.ok(!journal.appReport([event]).includes('private-fixture'));
console.log('PASS sources, levels, search, 1000/2500/5000 rows, clear, last exit and export allowlist');
