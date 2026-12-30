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
const exitAt = new Date(2025, 6, 9, 15, 2, 4).getTime();
const launch = (timestamp, reason = 'LowMemoryKill', code = 7, name = 'org.fixture') => journal.mainExit({
  lastExitReason: code, launchUTCTime: exitAt + 5000, lastExitMessage: 'private-fixture',
  lastExitDetailInfo: { processName:name, timestamp, killReason: reason, exitMsg:'private-fixture', pid:345, uid:678 }
}, 'org.fixture');
const historical = { previous:7, previousAt:exitAt, previousKind:1 };
for (const value of [exitAt / 1000, exitAt, exitAt * 1000]) {
  assert.deepEqual(launch(value), historical);
  assert.equal(journal.exitDetails(launch(value)), '2025-07-09 15:02:04\n系统内存不足');
}
assert.equal(journal.exitTitle(7), '主应用退出记录');
assert.equal(journal.exitTitle(11), 'VPN 扩展退出记录');
assert.equal(journal.exitDetails({previous:7}), '系统资源管控 · 退出时间未知');
assert.match(journal.exitDetails({...historical, previous:11}), /退出时间未知/);
for (const invalid of [-1, 42000, undefined, 'private-fixture', NaN, 1e20, exitAt + 6000]) {
  assert.equal(launch(invalid).previousAt, 0);
  assert.match(journal.exitDetails(launch(invalid)), /退出时间未知/);
}
assert.equal(launch(exitAt, 'private-fixture').previousKind, 0);
assert.match(journal.exitDetails(launch(exitAt,'RssThresholdKiller')), /应用内存超限/);
assert.equal(launch(exitAt,'LowMemoryKill',3).previousKind, 0);
assert.equal(launch(exitAt,'LowMemoryKill',7,'org.fixture:vpn').previous, 0);
assert.equal(journal.mainExit({lastExitReason:7,lastExitMessage:'CPU_EXT Highload'}, 'org.fixture').previousKind,3);
for (const code of [0,2,8,9,11,101]) assert.equal(launch(exitAt,'LowMemoryKill',code).previous,0);
assert.equal(journal.appKind('VPN 连接失败'),7);
assert.deepEqual(JSON.parse(journal.appReport([event])),[{at:5201,level:4,kind:7}]);
assert.ok(!journal.appReport([event]).includes('private-fixture'));
const incidents = {};
const memory = new Map();
const fileIo = {
  OpenMode:{WRITE_ONLY:1, CREATE:2, TRUNC:4},
  accessSync: file => memory.has(file),
  readTextSync: file => memory.get(file) ?? '',
  openSync: file => ({fd:file}),
  writeSync: (file, data) => { memory.set(file, data); return data.length; },
  renameSync: (temp, file) => { memory.set(file, memory.get(temp)); memory.delete(temp); },
  closeSync() {}, unlinkSync: file => memory.delete(file)
};
const incidentCode = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/vpn/VpnIncidents.ets'), 'utf8');
new Function('exports', 'require', ts.transpileModule(incidentCode, {
  compilerOptions: {target:ts.ScriptTarget.ES2021, module:ts.ModuleKind.CommonJS}
}).outputText)(incidents, id => id === '@kit.CoreFileKit' ? {fileIo} : journal);
const history = new incidents.VpnIncidents();
history.open('/private');
for (let i = 0; i < 24; ++i) history.failure('PRIVATE_TEXT ' + i);
history.failure('VPN 扩展无响应，请重试');
history.noticeLost();
assert.equal(memory.size, 2);
const filename = '/private/hdy-vpn-incidents.json';
assert.doesNotMatch([...memory.values()].join(''), /PRIVATE_TEXT|VPN|[\u4e00-\u9fff]/);
const reload = new incidents.VpnIncidents();
reload.open('/private');
assert.equal(reload.rows.length, 26);
assert.match(reload.rows[0].message, /通知/);
assert.match(reload.rows[1].message, /扩展无响应/);
assert.equal(reload.rows[1].kind, 7);
assert.ok(new Set(reload.rows.map(item => item.id)).size === 26);
assert.doesNotMatch(JSON.stringify(reload.rows), /PRIVATE_TEXT/);
assert.deepEqual(journal.combinedLogs(reload.rows, [], {...setup, since:reload.rows[0].at}), []);
reload.clear();
assert.equal(memory.size, 0);
for (const [reason, expected] of [[4,/速率过低/], [12,/进度更新超时/], [2,/系统已取消/], [0,/通知已移除/]]) {
  reload.noticeLost(reason);
  assert.match(reload.rows[0].message, expected);
  assert.equal(reload.rows[0].level, 3);
}
reload.clear();
memory.set(filename, '[{"code":-1,"at":2},{"code":1,"at":0,"message":"PRIVATE_TEXT"}]');
const corrupt = new incidents.VpnIncidents();
corrupt.open('/private');
assert.deepEqual(corrupt.rows, []);
corrupt.clear();
console.log('PASS bounded numeric VPN failure history, reason labels, redaction, malformed storage and clear');
console.log('PASS sources, levels, search, 1000/2500/5000 rows, clear, last exit and export allowlist');

const faultCode = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/vpn/VpnFaultWatch.ets'), 'utf8');
const watch = {};
let active, starts = 0, stops = 0;
const faultTypes = { APP_KILLED:'killed', APP_CRASH:'crash', APP_FREEZE:'freeze', RESOURCE_OVERLIMIT:'limit' };
const hiAppEvent = {
  event:faultTypes, domain:{OS:'os'},
  addWatcher(w) { active = w; starts++; return {}; },
  removeWatcher(w) { assert.equal(w, active); stops++; }
};
const messages = [];
const kits = {
  './VpnIncidents':incidents,
  './VpnLiveness':{observedVpnFault: pid => pid === 222},
  '@kit.PerformanceAnalysisKit':{hiAppEvent,hilog:{
    info(...args) { messages.push(args); }, warn(...args) { messages.push(args); }
  }}
};
new Function('exports', 'require', ts.transpileModule(faultCode, {
  compilerOptions: {target:ts.ScriptTarget.ES2021, module:ts.ModuleKind.CommonJS}
}).outputText)(watch, id => kits[id]);
const monitor = new watch.VpnFaultWatch();
const bundle = 'test.local';
const process_name = bundle + ':vpn';
monitor.start(bundle, reload);
monitor.start(bundle, reload);
assert.equal(starts, 1);
assert.deepEqual(active.appEventFilters, [{domain:'os',names:['killed','crash','freeze','limit']}]);
const time = Date.now() - 11000;
const post = (name, props) => active.onReceive('os', [{name,appEventInfos:[
  {name,params:{time, ...props,hilog:['PRIVATE_TRACE'],external_log:['PRIVATE_FILE']}}
]}]);
post('killed', {reason:'LowMemoryKill',calling_process_name:process_name, calling_pid:222});
post('killed', {reason:'LowMemoryKill',last_exit_detail_info:'bad JSON'});
post('killed', {reason:'LowMemoryKill',last_exit_detail_info:{process_name:bundle,pid:'222'}});
post('killed', {reason:'Upgrade',last_exit_detail_info:{process_name}});
post('killed', {reason:'UserRequest',last_exit_detail_info:{process_name}});
post('freeze', {process_name,time:-1});
post('crash', {process_name,bundle_name:'another.app'});
post('limit', {pid:500,resource_type:'fd'});
assert.deepEqual(reload.rows, []);
reload.recovered();
for (let i = 0; i < 2; i++) {
  post('killed', {reason:'LowMemoryKill',last_exit_detail_info:JSON.stringify({process_name,exit_msg:'PRIVATE'})});
}
post('crash', {time:time+1,process_name,crash_type:'NativeCrash'});
post('freeze', {time:time+2,process_name});
post('limit', {time:time+3,pid:222,resource_type:'fd'});
post('killed', {time:time+4,last_exit_detail_info:{process_name,kill_reason:'signalKill'}});
post('killed', {time:time+5,reason:'PRIVATE',last_exit_detail_info:{process_name}});
assert.equal(reload.rows.length, 7);
for (const [i, re] of [/重连/,/未识别/,/终止信号/,/文件描述符告警/,/卡死/,/原生进程/,/内存不足/].entries()) {
  assert.match(reload.rows[i].message, re);
}
const readback = new incidents.VpnIncidents();
readback.open('/private');
assert.deepEqual(readback.rows, reload.rows);
assert.doesNotMatch(JSON.stringify([reload.rows, messages, ...memory.values()]), /PRIVATE|test\.local/);
monitor.stop();
monitor.stop();
assert.equal(stops, 1);
post('killed', {reason:'CPUHighload',last_exit_detail_info:{process_name}});
assert.equal(reload.rows.length, 7);
console.log('PASS VPN system reports: process identity, deferred delivery, deduplication, stop and privacy');

// v0.1.2 stored only two broad buckets. Preserve their severity and meaning.
memory.clear();
memory.set(filename, JSON.stringify([
  {code:102,at:20,pssKB:'PRIVATE',rssKB:{raw:'PRIVATE'}},
  {code:103,at:19}, {code:115,at:18}, {code:118,at:17}
]));
const upgraded = new incidents.VpnIncidents();
upgraded.open('/private');
assert.deepEqual(upgraded.rows.map(r => [r.kind,r.level]), [[102,4],[103,4],[115,3],[118,3]]);
assert.match(upgraded.rows[0].message, /系统内存压力.*旧记录/);
assert.match(upgraded.rows[1].message, /内存超限.*旧记录/);
assert.doesNotMatch(upgraded.rows[0].message, /PSS|RSS/);
monitor.start(bundle, upgraded);
const goCode = fs.readFileSync(path.join(__dirname, '../native/go/journal.go'), 'utf8');
const labels = goCode.match(/var vpnFaultKinds = \[\.\.\.\]string\{([^}]+)\}/)[1].match(/"[^"]+"/g);
const reasons = [
  ['LowMemoryKill', /按优先级/], ['SwapFull', /交换空间/], ['OomKiller', /内核.*OOM/],
  ['ResourceLeak(PSSLeak)', /PSS 超限/], ['ResourceLeak(PSSSoftLeak)', /PSS 超过.*两倍/],
  ['RssThresholdKiller', /RSS 超限/], ['ResourceLeak(VMALeak)', /VMA/], ['JsHeapSleepCleanKill', /JS 堆超限/]
];
for (const [i,[reason,label]] of reasons.entries()) {
  const data = {process_name,kill_reason:reason,pss:'123456',rss:234567,exit_msg:'PRIVATE'};
  const details = i % 2 ? JSON.stringify(data) : data;
  post('killed', {time:time+i, last_exit_detail_info:details});
  const row = upgraded.rows[0];
  assert.equal(row.kind, 119+i);
  assert.equal(row.level, 4);
  assert.match(row.message, label);
  assert.match(row.message, /PSS 123456 KB · RSS 234567 KB$/);
  assert.match(labels[row.kind-100], label, 'exported diagnosis must match the local event');
}
const saved = new incidents.VpnIncidents();
saved.open('/private');
assert.deepEqual(saved.rows, upgraded.rows);
const newFile = [...memory.keys()].find(name => name !== filename && JSON.parse(memory.get(name)).some(row => row.code === 119));
assert.deepEqual(Object.keys(JSON.parse(memory.get(newFile))[0]).sort(), ['at','code','pssKB','rssKB']);
assert.doesNotMatch(JSON.stringify([upgraded.rows, messages, memory.get(newFile)]), /PRIVATE|test\.local/);
assert.deepEqual(JSON.parse(journal.appReport(upgraded.rows)),
  upgraded.rows.map(({at,level,kind}) => ({at,level,kind})));
for (const [i,bad] of [0, -1, 1.5, 2147483648, '123 KB','1e3','-12','private',{},true,null].entries()) {
  post('killed', {time:time+20+i, reason:'SwapFull', last_exit_detail_info:{process_name,pss:bad,rss:'42'}});
  assert.doesNotMatch(upgraded.rows[0].message, /PSS/);
  assert.match(upgraded.rows[0].message, /RSS 42 KB$/);
}
post('limit', {time:time+40,pid:222,resource_type:'pss_memory',last_exit_detail_info:{pss:'123456'}});
assert.equal(upgraded.rows[0].level, 3);
assert.doesNotMatch(upgraded.rows[0].message, /PSS/);
monitor.stop();
console.log('PASS VPN memory reports: legacy codes, OS pressure vs process limits, safe KB fields and ZIP labels');

// Each 24-hour bucket is split by event family. A burst in one must not
// rotate other families or the previous seven complete days.
memory.clear();
const realNow = Date.now;
const dayMs = 86400000;
const anchor = Date.UTC(2026, 11, 6, 9);
const reopen = () => {
  const instance = new incidents.VpnIncidents();
  instance.open('/private');
  return instance;
};
try {
  let now = anchor;
  Date.now = () => now;
  const stream = reopen();
  for (let d=0; d<8; ++d) {
    now = anchor + dayMs*d;
    stream.systemFault(incidents.VpnFault.LowMemoryKill, now-1, 98304);
    stream.network('failed');
    stream.noticeSuspension(true,11,460,34,8);
  }
  for (let i=0; i<270; ++i) stream.noticeLost(12);
  const recent = reopen();
  const retained = recent.rows;
  assert.equal(retained.filter(item=>item.group===1).length,8);
  assert.equal(retained.filter(item=>item.group===2).length,8);
  assert.equal(retained.filter(item=>item.group===3).length,7+256);
  assert.ok(retained.some(item=>item.at>=now*1000 && item.reportKind===244));
  assert.match(retained.find(item=>item.reportKind===244).message,/不合规.*460 秒.*34 秒.*8 秒/);
  const prior = journal.eventDay(anchor*1000);
  assert.match(journal.logLine(retained.at(-1)), /^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}/);
  const sample = {id:-1,at:1,source:2,kind:0,level:2,message:'同网重连',group:2};
  const merged = journal.combinedLogs([], [sample], {...setup,capacity:1}, [...retained,sample]);
  assert.equal(merged.length,retained.length+1, 'a route event should appear only once');
  assert.equal(journal.filterLogs(merged,setup,'',prior,0).length,3);
  assert.equal(journal.filterLogs(merged,setup,'',prior,1).length,1);
  assert.equal(journal.filterLogs(merged,setup,'',prior,2).length,1);
  assert.equal(journal.filterLogs(merged,setup,'',prior,3).length,1);
  assert.equal(journal.filterLogs(merged,setup,prior).length,3);
  const report = JSON.parse(journal.appReport(Array(5000).fill(event),retained));
  assert.equal(report.length,5000+retained.length);
  assert.equal(report.at(-1).kind,119);
  assert.equal(report.find(item=>item.kind===244).progressAge,34);
  assert.doesNotMatch(JSON.stringify(report), /private-fixture|pss|rss|message|[\u4e00-\u9fff]/i);
  const labels = goCode.match(/var incidentKinds = \[\.\.\.\]string\{([^}]+)\}/)[1].match(/"[^"]+"/g);
  const names = incidentCode.match(/const LABELS: string\[\] = \[([^\]]+)\]/)[1].match(/'[^']+'/g);
  assert.deepEqual(labels.map(v=>v.slice(1,-1)),names.map(v=>v.slice(1,-1)));
  // Simulated interrupted write followed by a failed rename. Keep the
  // previous durable record even though this process sees the latest one.
  const normalWrite = fileIo.writeSync, normalRename = fileIo.renameSync;
  fileIo.writeSync = (file,data) => normalWrite(file,data.slice(0,7));
  recent.network('offline');
  fileIo.writeSync = normalWrite;
  fileIo.renameSync = () => { throw new Error('test'); };
  recent.network('online');
  fileIo.renameSync = normalRename;
  assert.deepEqual(reopen().rows,retained);
  assert.ok([...memory.keys()].every(k=>!k.endsWith('.tmp')));
  now += dayMs;
  recent.network('recovered');
  recent.network('PRIVATE');
  recent.mainExit({previous:6,previousKind:2,previousAt:now-1});
  recent.mainExit({previous:6,previousKind:2,previousAt:now-1});
  recent.mainExit({previous:11,previousAt:now-2});
  recent.noticeSuspension(true,19);
  recent.noticeSuspension(true,9,-1,0,999999999);
  const later = reopen();
  assert.ok(later.rows.every(item=>item.at > anchor*1000+100000));
  assert.equal(later.rows.filter(item=>item.message.includes('主应用')).length,1);
  assert.match(later.rows.find(item=>item.message.includes('主应用')).message,/内存超限/);
  assert.match(later.rows[0].message,/原因 9 · 距进度更新 0 秒$/);
  assert.match(later.rows[1].message,/用户授权/);
  assert.equal(later.rows[2].level,2);
  later.clear();
  assert.equal(memory.size,0);
  assert.deepEqual(reopen().rows,[]);
} finally {
  Date.now = realNow;
}
console.log('PASS 8 daily buckets, independent categories, dates, source deduplication, atomic writes and numeric export');

async function checkLaunch() {
  const index = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/pages/Index.ets'), 'utf8');
  const method = index.match(/  private async openJournal\(\)[\s\S]*?\n  \}/)[0];
  const js = ts.transpileModule('class Page { ' + method + ' }', {
    compilerOptions: {target:ts.ScriptTarget.ES2021}
  }).outputText;
  const storage = new Map([['hdyLastExit', launch(exitAt)]]);
  storage.setOrCreate = storage.set;
  const requests = [], dialogs = [], events = [];
  const core = { command: async input => {
    const request = JSON.parse(input);
    requests.push(request);
    return JSON.stringify({journal:{prompt:!!request.index, settings:{...setup,...historical}}});
  }};
  const page = new Function('AppStorage','core','exitTitle','exitDetails', js + '\nreturn new Page();')(
    storage, core, journal.exitTitle, journal.exitDetails);
  Object.assign(page, {active:true,visible:true, inputContext: () => ({filesDir:'/private'}),
    controller: { incidents:{ open() {}, mainExit(record) { assert.deepEqual(record,historical); } } },
    getUIContext: () => ({showAlertDialog: dialog => dialogs.push(dialog)}), record: text => events.push(text)});
  await page.openJournal();
  await page.openJournal();
  assert.deepEqual(requests.map(r => r.index), [7,0]);
  assert.deepEqual(JSON.parse(requests[0].settings), historical);
  assert.equal(dialogs.length, 1);
  assert.equal(dialogs[0].title, '主应用退出记录');
  assert.equal(dialogs[0].message, journal.exitDetails(historical));
  assert.deepEqual(events, [], 'history must not create a new live failure event');
  console.log('PASS main exit time, classification, privacy, launch dialog and no false live incident');
}
checkLaunch().catch(error => { console.error(error); process.exitCode = 1; });
