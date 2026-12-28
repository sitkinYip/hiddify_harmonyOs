// Run Use-DevEco.ps1 first. All addresses below belong to documentation
// ranges. Load the production effectiveSettings() so guard exceptions and
// exclusions are tested together with the UI verdicts, without real traffic.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
function load(file, imports) {
  const src = fs.readFileSync(path.resolve(__dirname, '../entry/src/main/ets', file + '.ets'), 'utf8');
  const js = ts.transpileModule(src, {
    compilerOptions: {target:ts.ScriptTarget.ES2021, module:ts.ModuleKind.CommonJS}
  }).outputText;
  const exports = {};
  new Function('exports', 'require', js)(exports, name => {
    assert.ok(Object.hasOwn(imports, name), 'unexpected module ' + name);
    return imports[name];
  });
  return exports;
}
const settings = load('settings/SettingsStore', {
  '../components/NodeRegion': load('components/NodeRegion', {}),
  './ProviderOptions': load('settings/ProviderOptions', { '@kit.ArkTS': {} }),
  '@kit.CoreFileKit': {},
  '@kit.AbilityKit': {}, '@kit.ArkTS': {util:{generateRandomUUID:()=>'example-rule'}}, '@kit.ArkData': {}
});
const api = load('profiles/NetworkChecks', {'../settings/SettingsStore':settings});
const address = (ip, asn, country) => ({
  ip, asn, country, org: '', region: '', city: '', zone: '', registered: '', network: ''
});
const real = address('192.0.2.1', 64512, 'CN');
const ipv4 = address('203.0.113.1', 64513, 'JP');
const ipv6 = address('2001:db8:1::1', 64513, 'JP');
const leakedV6 = address('2001:db8:2::1', 64512, 'CN');
const publicDns = address('198.51.100.1', 13335, 'US');
const chosen = address('198.51.100.2', 64514, 'US');
const baseline = {done:true, v4:ipv4, v6:ipv6, dns:[publicDns], rtc:[ipv6]};
const empty = {...settings.defaultSettings(),cnDirect:false,splitDns:false,ipv6:true,ipv6Mode:'prefer_ipv4'};
assert.deepEqual(api.directRoutes(settings.defaultSettings()), ['国内直连']);
assert.deepEqual(api.directRoutes({...settings.defaultSettings(),routeRegion:'ru'}), ['俄罗斯直连']);
assert.deepEqual(api.directRoutes({...settings.defaultSettings(),routeRegion:'other'}), []);
function cards(patch = {}, local = real, config = empty, peers = []) {
  const rows = api.leakCards({...baseline, ...patch}, local, config, 'CN', peers, undefined, leakedV6);
  return Object.fromEntries(rows.map(row => [row.id, row]));
}

assert.equal(api.sameNetwork(real, {...real, asn:0}), true);
assert.equal(api.sameNetwork(leakedV6, real), true);
assert.equal(api.sameNetwork(ipv4, real), false);
assert.equal(api.sameNetwork({...real, asn:0}, {...ipv4, asn:0}), false);
assert.equal(api.sameNetwork(real, undefined), false);
assert.equal(api.classify(real, real, [real], 'CN', true, real).level, 3);
assert.equal(api.classify(ipv6, real, [ipv4], 'CN').level, 0);
assert.equal(api.classify(address('198.51.100.11',64518,'CA'), real, [ipv4], 'CN').level, 2);
assert.notEqual(api.classify({...leakedV6, asn:64518}, real, [ipv4], 'CN').level, 0);
assert.equal(api.overallLevel(Object.values(cards())), 0);
console.log('PASS matching IP or nonzero ASN, precedence, independent networks and country hint');

assert.equal(cards({v6: leakedV6}).exit.level, 3);
assert.equal(cards({v4: real}).exit.level, 3);
assert.equal(cards({seen: [real]}).exit.level, 3);
assert.equal(cards({v6: {...ipv6, asn:64519, country:'GB'}}).exit.level, 2);
assert.equal(cards({v6:undefined}).exit.level, 0);
assert.equal(cards({v4:undefined, v6:undefined, fallback:ipv4}).exit.level, 1);
assert.equal(cards({v4:undefined, v6:undefined, fallback:real}).exit.level, 3);
assert.equal(cards({seen:[ipv4]}).exit.rows.filter(r=>r.text===ipv4.ip).length, 1);
assert.ok(cards({preferred:'IPv6',alternate:'IPv4'}).exit.rows.some(row=>
  row.text==='IPv6' && row.note.includes('IPv4')));
console.log('PASS IPv6 leak versus safe IPv6, no IPv6, independent IP family fallback and DNS-observed exits');

for (const asn of [13335, 15169, 19281, 42, 36692]) {
  assert.equal(cards({dns:[{...publicDns,asn}]}).dns.level, 0);
}
assert.equal(cards({dns:[chosen],configured:chosen}).dns.level, 0);
assert.equal(cards({dns:[{...chosen,ip:'198.51.100.4'}],configured:chosen}).dns.level, 0);
assert.equal(cards({dns:[publicDns],configured:chosen}).dns.level, 2);
assert.equal(cards({dns:[real],configured:real}).dns.level, 3);
assert.equal(cards({dns:[address('198.51.100.5',64517,'JP')]}).dns.level, 0);
assert.equal(cards({dns:[],configured:chosen}).dns.level, 1);
assert.equal(cards({rtc:[real, ipv6]}).rtc.level, 3);
assert.equal(cards({rtc:[publicDns]}).rtc.level, 2); // the DNS allowlist must not bless STUN
assert.equal(cards({rtc:[]}).rtc.level, 1);
assert.equal(cards({}, real, empty, [{...leakedV6,port:8080}]).torrent.level, 3);
assert.ok(cards({}, real, empty, [{...ipv4,port:8080}]).torrent.rows[0].text.includes('8080'));
console.log('PASS chosen DNS answer, public resolvers, mismatches, missing data, STUN and peer ports');

const missing = api.leakCards({done:true}, undefined, empty, '');
assert.equal(api.leakCards(baseline, undefined, empty, '', [], '查询中')[0].rows[0].text,'查询中');
assert.equal(api.leakCards(baseline, {...real,source:'Cloudflare'}, empty, '')[0].rows[0].label,'直连 IPv4 · Cloudflare');
assert.equal(api.leakCards(baseline, real, empty, '')[0].level, 1);
assert.equal(api.leakCards(baseline, undefined, empty, '', [], undefined, leakedV6)[0].level, 1);
assert.equal(api.leakCards({...baseline, v6:undefined}, undefined, empty, '', [], undefined, leakedV6)[0].level, 1);
assert.equal(api.leakCards({...baseline, v4:undefined}, real, empty, '')[0].level, 1);
assert.equal(api.leakCards({...baseline, v6: leakedV6}, real, empty, '')[0].level, 3);
assert.equal(api.leakCards(baseline, undefined, empty, '', [], 'VPN 扩展未响应')[0].rows[0].text,'VPN 扩展未响应');
assert.equal(api.overallLevel(missing), 1);
assert.equal(api.leakCards(baseline, undefined, empty, '')[0].level, 1);
assert.equal(api.overallLevel([1,0,2,3].map(level=>({level}))),3);
assert.equal(api.overallLevel([0,2,1].map(level=>({level}))),2);
const directRule = {...settings.newRule(), domains:['direct.invalid'], name:'Bypass',outbound:'direct'};
const set = {file:'demo.srs', enabled:true, name:'List', outbound:'direct'};
const exceptions = {...empty, appMode:'include', apps:['org.example.app'], bypassLan:true, final:'direct',
  cnDirect:true, rules:[directRule,{...directRule,enabled:false},{...directRule,outbound:'block'}],
  ruleSets:[set,{...set,enabled:false},{...set,outbound:'proxy'}]};
assert.deepEqual(api.directRoutes({...empty,bypassLan:true}),[]);
assert.deepEqual(api.directRoutes(exceptions), ['默认直连','国内直连','仅代理指定应用','Bypass','List']);
assert.equal(cards({},real,exceptions).route.level,2);
assert.deepEqual(api.directRoutes({...exceptions,appMode:'exclude',killSwitch:true,killSwitchCustomRouting:false}),
  ['默认直连','指定应用绕过 VPN','Bypass','List']);
assert.ok(api.directRoutes({...exceptions,killSwitch:true,killSwitchCustomRouting:true}).includes('国内直连'));
assert.equal(exceptions.cnDirect,true);
console.log('PASS explicit route exceptions, app mode, LAN-only, guard policy and missing direct baseline');

// Index order follows v6.2.1 v2/hcore/hcore.proto NetworkCheckId,
// NetworkCheckStatus and NetworkSuggestion.
const labels = ['HTTP 连通性','系统 DNS','公共 DNS · UDP','TLS','QUIC','IPv6'];
const results = labels.map((_,id)=>({
  id, status:id%4, targets:[
    {name:'probe.invalid',status:0,time:0,reason:''},
    {name:'probe.invalid',status:1,time:26,reason:''},
    {name:'probe.invalid',status:2,time:12,reason:'wrong'},
    {name:'probe.invalid',status:3,time:5000,reason:'timeout'}
  ]
}));
const probes = api.networkCards({results});
assert.deepEqual(probes.map(row=>row.name), labels);
assert.deepEqual(probes.map(row=>row.level),[1,0,2,3,1,0]);
assert.deepEqual(probes[0].rows.map(row=>row.text),['检测中','通过','响应异常','超时']);
assert.equal(probes[0].rows[0].note,'');
assert.equal(probes[0].rows[1].note,'26 ms');
assert.deepEqual(api.networkCards({}),[]);
assert.deepEqual(api.SUGGESTIONS, ['检测中','网络通畅','部分 TLS 站点可达','UDP 可用','只有 DNS 可用',
  '网络可能需要登录','未检测到网络连接','仅 HTTP 可用']);
assert.equal(api.SUGGESTION_NOTES.length,api.SUGGESTIONS.length);
assert.ok(api.SUGGESTION_NOTES.slice(1).every(note=>!!note));
console.log('PASS six network checks, timing, partial replies, timeouts and all eight recommendation states');
