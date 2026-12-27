// Run after Use-DevEco.ps1. The catalog, HTTP requests and clock are local fixtures.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME, 'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
function load(name, deps) {
  const file = path.resolve(__dirname, '../entry/src/main/ets/settings', name + '.ets');
  const src = fs.readFileSync(file, 'utf8');
  const js = ts.transpileModule(src, {compilerOptions:{target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS}});
  const mod = {};
  new Function('exports', 'require', js.outputText)(mod, key => deps[key] ?? {});
  return mod;
}
const s = load('SettingsStore', {'@kit.ArkTS': {url: {URL:{parseURL:input=>new URL(input)}},
  util: {TextEncoder: {create: () => ({encodeInto: t => Buffer.from(t)})}}}});
const r = load('AppRouting', {'./SettingsStore': s});
const self='org.example.self';
const config = {...s.defaultSettings(), appMode:'include', apps:['org.demo.a']};
const first = r.appLists(config);
let next = r.pickMode(first, 'exclude');
assert.deepEqual(s.currentApps(next), []);
next = r.addApps(next,['org.demo.b']);
const off = r.applyAppLists(config, r.pickMode(next,'all'), false);
assert.deepEqual(off.apps, []);
assert.equal(off.appMode, 'all');
assert.deepEqual(s.currentApps(r.appLists(off)), ['org.demo.b']);
assert.deepEqual(s.currentApps(r.pickMode(next,'include')), ['org.demo.a']);
assert.deepEqual(r.clearAppList(next).include, first.include);
const resumed = r.applyAppLists(off, r.appLists(off), true);
assert.equal(s.validateSettings(resumed, self), '');
assert.equal(s.effectiveSettings(resumed).appLists, undefined);
const copy = s.copySettings(resumed);
copy.appLists.exclude.selected.pop();
assert.ok(s.validateSettings(copy, self));
assert.deepEqual(resumed.appLists.exclude.selected, ['org.demo.b']);
console.log('PASS legacy settings, independent lists, suspend, restore, clear and invalid projections');

const installed = ['com.tencent.wechat', 'ru.app', 'ru.abc.demo', 'rus.demo', 'org.demo.a'];
assert.equal(r.regionFile('exclude', 'ru'), 'direct_ru');
assert.equal(r.regionFile('include', 'cn'), 'proxy_cn');
assert.throws(()=>r.regionFile('include', '../cn'));
assert.throws(()=>r.regionFile('include','other'));
assert.deepEqual(r.recommendedApps('ru.*\r\norg.demo.a\nru.*\n',installed),['ru.app','ru.abc.demo','org.demo.a']);
assert.throws(()=>r.recommendedApps('   ',installed));
assert.throws(()=>r.recommendedApps('<html>',installed));
assert.throws(()=>r.applySuggestions(next,'local',[], '',self,1));
const auto = r.applySuggestions(next,'local',installed,'',self,1);
const removed = r.toggleApp(auto, installed[0]);
assert.deepEqual(s.currentApps(removed), ['org.demo.b']);
assert.deepEqual(s.currentApps(r.restoreRemoved(removed)), s.currentApps(auto));
const forced = r.toggleApp(removed, installed[0]);
assert.deepEqual(s.currentApps(r.resetSuggestions(forced)), ['org.demo.b',installed[0]]);
assert.deepEqual(r.toggleApp(forced, installed[0]), auto);
assert.deepEqual(r.pickMode(removed,'include').recommended,[]);
assert.deepEqual(r.pickMode(removed,'include').exclude.deselected,[installed[0]]);
console.log('PASS official prefix, three-state picks, restore, region/mode changes and local matches');

for (const file of [true,false]) {
  const raw=r.exportAppLists(removed,file);
  assert.ok(!raw.includes('recommended')&&!raw.includes('region'));
  const data=r.importAppLists(auto,raw,self);
  assert.deepEqual(data,removed);
}
for (const bad of ['[]','{}','null','{"include":null}','{"exclude":{"selected":"org.demo"}}',
  JSON.stringify({include:{selected:[self]}}), JSON.stringify({include:{selected:['org.demo.a'],deselected:['org.demo.a']}}),
  JSON.stringify({include:{selected:Array.from({length:256},(_,i)=>'org.test'+i)}}),
  JSON.stringify({exclude:{deselected:['ru.*']}})]) assert.throws(()=>r.importAppLists(auto,bad,self));
console.log('PASS Android v6.2.1 file/clipboard round trips, invalid lists rejected');

const requests=[];
let responses=[],active=true, opened=0, closed=0;
class CatalogStore {
  async load(){ opened++; return {apps:installed.map(bundleName=>({bundleName}))}; }
  async close(){closed++;}
}
const http={
  createHttp:()=>({request:async(url,opt)=>{
    requests.push(url);
    assert.equal(opt.maxRedirects, 0);
    assert.equal(opt.maxLimit, r.LIST_LIMIT);
    const reply=responses.shift();
    if (reply==='stale') { active=false;throw Error('stale'); }
    if (!reply) throw Error('simulated failure');
    return {responseCode:reply[0],result:new TextEncoder().encode(reply[1]).buffer};
  },destroy(){}}),RequestMethod:{GET:'GET'},HttpDataType:{ARRAY_BUFFER:0}
};
const github = load('../profiles/PublicGithub', {});
global.AppStorage = {get:() => ''};
const remote = load('AppRecommendations',{'./AppRouting':r,'./SettingsStore':s,
  '../profiles/PublicGithub':github,
  './AppCatalog':{CatalogStore}, '@kit.NetworkKit':{http},
  '@kit.ArkTS':{util:{TextDecoder:{create:()=>({decodeToString:bytes=>Buffer.from(bytes).toString()})}}}});
async function scheduled(config) {
  return remote.scheduledAppLists({applicationInfo:{name:self}},config,()=>active);
}
(async()=>{
  assert.equal(await scheduled(off),undefined);
  assert.equal(await scheduled(resumed),undefined);
  assert.equal(opened,0);
  await scheduled(r.applyAppLists(config,auto,true));
  assert.equal(requests.length,0);
  const official=r.applyAppLists(config,{...next,region:'ru',source:'hiddify',updatedAt:1},true);
  assert.equal(r.suggestionsDue(official,86400000),false);
  assert.equal(r.suggestionsDue(official,86400001),true);
  responses=[null,[200,'ru.*']];
  const fresh=await scheduled(official);
  assert.deepEqual(fresh.apps,['org.demo.b','ru.app','ru.abc.demo']);
  assert.equal(await scheduled(fresh),undefined);
  assert.equal(requests.length,2);
  for(const url of requests) assert.ok(url.endsWith('/direct_ru')&&!url.includes('org.demo'));
  responses=[[404,'']];
  await assert.rejects(scheduled(official),/暂无/);
  responses=['stale',[200,'ru.*']];
  assert.equal(await scheduled(official),undefined);
  assert.equal(responses.length,1);
  assert.equal(opened,closed);
  console.log('PASS daily schedules, no-network local mode, private matching, mirror and stale cancellation');
})().catch(error=>{console.error(error);process.exitCode=1});
