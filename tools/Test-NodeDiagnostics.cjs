// Run after Use-DevEco.ps1. Synthetic inputs only, no network or device.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/profiles/NodeDiagnostics.ets'), 'utf8');
const js = ts.transpileModule(source, {
  compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
}).outputText;
const api = {};
new Function('exports', js)(api);
assert.deepEqual(['plaintext', 'no_cipher', 'weak_cipher', 'tls_insecure', 'unknown', ''].map(api.warningLabel),
  ['明文传输', '未加密', '加密算法较弱', '已跳过 TLS 证书校验', '安全性较低', '']);

const auto = '#hdy-auto#';
const names = ['First', 'Second', 'Third'];
const member = (selected, active, distributed, recent) =>
  api.activeMember(selected, names, auto, active, distributed, recent);
assert.deepEqual(api.eligibleDelays([3,5,21,0], [1], [0]), [-1,-1,21,0]);
assert.equal(member('Second', 0, false, 2), 1);
assert.equal(member('First', 1, true, 2), 0);
assert.equal(member('Removed', 0, true, 2), -1);
assert.equal(member(auto, 0, false, 2), 0);
assert.equal(member(auto, 0, true, 2), 2);
assert.equal(member(auto, 2, true, 0), 0);
assert.equal(api.activeMember(auto, [], auto, 0, false, 0), -1);
for (const invalid of [-1, 3, 1.5, NaN, Infinity, undefined]) {
  assert.equal(member(auto, invalid, false, 1), -1);
  // A distributed group must not substitute its active index for a missing recent choice.
  assert.equal(member(auto, 1, true, invalid), -1);
}
console.log('PASS manual picks, automatic choices, recent distributed assignments and stale indexes');

const info = (index, server, exit) => ({
  index, server: { country: server, ip: '192.0.2.1' }, exit: { country: exit, ip: '192.0.2.2' },
  protocol: 'socks', warning: 'private diagnostic', services: []
});
const single = api.rememberFlag([], info(1, 'DE', 'JP'), 3);
assert.deepEqual(single, [{index: 1, server: 'DE', exit: 'JP'}]);
assert.deepEqual(api.flagFor(single, 1), single[0]);
assert.deepEqual(api.flagFor(single, 0), {index: 0, server: '', exit: ''});
for (const invalid of [-1, 3, 0.5, NaN, Infinity]) {
  assert.strictEqual(api.rememberFlag(single, info(invalid, 'DE', 'US'), 3), single);
}
assert.strictEqual(api.rememberFlag(single, info(0, '', ''), 3), single);
assert.deepEqual(api.rememberFlag(single, info(1, '', ''), 3), []);
const next = api.rememberFlag(single, info(0, '', 'US'), 3);
const updated = api.rememberFlag(next, info(1, 'FR', ''), 3);
assert.deepEqual(updated, [{index: 1, server: 'FR', exit: ''}, {index: 0, server: '', exit: 'US'}]);
assert.deepEqual(single, [{index: 1, server: 'DE', exit: 'JP'}]);
let flags = [];
for (let i = 0; i < 64; i++) flags = api.rememberFlag(flags, info(i, 'US', 'JP'), 65);
flags = api.rememberFlag(flags, info(0, 'DE', 'FR'), 65);
flags = api.rememberFlag(flags, info(64, 'FR', 'JP'), 65);
assert.equal(flags.length, 64);
assert.deepEqual(flags.slice(0, 2).map(item => item.index), [64, 0]);
assert.equal(api.flagFor(flags, 1).server, '');
assert.equal(new Set(flags.map(item => item.index)).size, 64);
console.log('PASS bounded flag cache, partial lookups, no duplicate indexes or retained address details');

// v6.2.1 v2/hcore/service_check.go registers sites in this order, independent
// of the order in which their requests complete.
const services = [
  ['chatgpt', 'ChatGPT'], ['claude', 'Claude'], ['gemini', 'Gemini'], ['grok', 'Grok'],
  ['copilot', 'Copilot'], ['antigravity', 'Antigravity'], ['notebooklm', 'NotebookLM'],
  ['qwen', '通义千问'], ['meta_ai', 'Meta AI'], ['netflix', 'Netflix'],
  ['youtube_premium', 'YouTube Premium'], ['youtube_music', 'YouTube Music'], ['spotify', 'Spotify'],
  ['prime_video', 'Prime Video'], ['tiktok', 'TikTok'], ['discord', 'Discord'],
  ['google_search', 'Google 搜索'], ['wikipedia_editing', '维基百科编辑'], ['steam', 'Steam'],
  ['playstation', 'PlayStation'], ['ip_type', 'IP 类型']
];
assert.deepEqual(api.SITE_IDS, services.map(([id]) => id));
for (const [id, title] of services) assert.equal(api.serviceName(id), title, id);
assert.equal(api.serviceName('unknown-site'), '未知服务');
for (const [status, text] of ['检测中', '可用', '部分可用', '受限', '未知', '检测失败'].entries()) {
  const result = {id: 'chatgpt', category: 0, status, region: '', detail: 'private diagnostic'};
  assert.equal(api.serviceResult(result), text);
  assert.equal(api.serviceResult({...result, region: 'JP'}), text + ' · JP');
}
assert.equal(api.serviceResult({status: 88, region: ''}), '未知');
assert.equal(api.addressKinds({kinds: ['datacenter', 'vpn', 'proxy']}), '数据中心、VPN、代理');
assert.equal(api.addressKinds({kinds: ['untrusted', 'constructor']}), '');
assert.equal(api.addressKinds({}), '');
assert.equal(api.serviceReason({reason: 'originals'}), '仅可播放自制内容');
assert.equal(api.serviceReason({reason: 'private-token'}), '');
console.log('PASS 21 service IDs in core order, Chinese labels, all verdicts and optional regions');

for (const [code, text] of [
  [14, '节点已变化，请重新打开详情'], [19, '连接 VPN 后再检测'], [23, '已有检测正在进行'],
  [24, '未及时收到核心响应'], [27, '该节点已用作链式代理，无法单独检测'], [29, '该链路无法单独检测'],
  [987, '未能获取节点信息，请重试']
]) assert.equal(api.infoError(code), text);
for (const [code, text] of [
  ['network', '连接失败，请检查网络或更换节点'], ['timeout', '连接超时'],
  ['tls', 'TLS 验证失败，请检查证书和服务器名称'], ['dns', '无法解析服务器地址'],
  ['dependent', '该节点依赖其他出站'], ['lookup', '未能查到 IP 信息'], ['private diagnostic', '']
]) assert.equal(api.issueLabel(code), text);
console.log('PASS diagnostic errors, known failure labels and private fallback');

for (const live of [true, false]) {
  assert.equal(api.statusDelay(143, live), '143 ms');
  assert.equal(api.statusDelay(-2, live), '测速中');
  assert.equal(api.statusDelay(-1, live), '无响应');
  assert.equal(api.statusDelay(0, live), live ? '测延迟' : '未测速');
}
assert.equal(api.statusDelay(0), '未测速');
assert.equal(api.failedPool([-1, -1], 2, false), true);
assert.equal(api.failedPool([-1, -1], 2, true), false);
assert.equal(api.failedPool([-1], 2, false), false);
assert.equal(api.failedPool([], 0, false), false);
assert.equal(api.failedChecks(undefined, 2, false), false);
assert.equal(api.failedChecks([-1, 0], 2, false), false);
assert.equal(api.failedChecks([-1, -1], 2, false, [0], [1]), false);
assert.equal(api.failedChecks([-1, -1, 0], 3, false, [2], [1]), true);
assert.equal(api.failedChecks([-1, 80], 2, false), false);
assert.equal(api.failedChecks([-1, -1], 2, true), false);
for (const value of [-2, 0, 53]) assert.equal(api.failedPool([-1, value], 2, false), false);
console.log('PASS latency states and only completed all-failed pools report no available node');
