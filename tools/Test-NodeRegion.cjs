// Run after Use-DevEco.ps1. All examples are synthetic.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const root = path.join(__dirname, '../entry/src/main');
const input = fs.readFileSync(path.join(root, 'ets/components/NodeRegion.ets'), 'utf8');
const code = ts.transpileModule(input, {
  compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
}).outputText;
const api = {};
new Function('exports', code)(api);
const { nodeRegion, nodeLabel, flagCountries } = api;

const examples = new Map([
  ['hk', ['香港 01', '中国香港', '中國香港', 'HK01', 'HK-02', 'HK_CN2', 'HKG_03', '沪深 · HongKong',
    'Hong Kong IPLC', 'Hong-Kong', '[hk] 01', '🇭🇰线路甲', '🇭🇰 🇭🇰', '港 03', 'HK 上海中转至香港']],
  ['tw', ['台灣', '臺灣', 'TW-1', 'TPE01', '中国台湾', '台北', 'Taiwan']],
  ['mo', ['澳门', '澳門', 'Macao', 'Macau']],
  ['jp', ['🇯🇵', '東京', '日本', '线路_日_3', 'nrt-01', '大阪', '东京', 'HKG -> JP07', 'US → JP', '🇭🇰➡🇯🇵']],
  ['kr', ['首爾', 'Seoul', 'south korea', '韩国', '한국']],
  ['sg', ['新加坡', '新 03', 'SGP04', 'Singapore', '香港中转至新加坡', 'sg_01']],
  ['us', ['美國', '美国', 'US01', 'us-12', 'USA | Premium', 'United States', '洛杉矶', 'new york', 'US-WEST 01', '🇺🇸 alternative']],
  ['gb', ['UK-1', 'United Kingdom', 'London', '英国', 'GB-London', '🇬🇧']],
  ['au', ['澳洲', '悉尼', 'Australia']], ['fr', ['Paris', '法国']], ['de', ['德國', 'Germany']],
  ['nl', ['荷兰', 'Amsterdam']], ['ch', ['瑞士', 'Zürich']], ['ru', ['Москва', '俄罗斯', 'Moscow']],
  ['ca', ['加拿大', 'Canada']], ['cn', ['中国', 'CN-01']], ['in', ['India', '印度']],
  ['id', ['印度尼西亚', '印尼', 'Jakarta']], ['ro', ['罗马尼亚']], ['by', ['白俄罗斯']],
  ['', ['unknown', '🇿🇿', '', 'DIRECT', '节点 01', 'AUTO', '#hdy-auto#', 'US | JP', '香港 日本', 'HKG → unknown',
    '🇭🇰 🇯🇵', 'SS + WS', 'VIP 02', 'SS 100 GB', 'CN2', 'status', 'AustraliaCanada', 'Contact us in chat']]
]);
let count = 0;
for (const [region, labels] of examples) {
  for (const label of labels) {
    count++;
    assert.equal(nodeRegion(label), region, label);
  }
}

assert.equal(nodeLabel('🇯🇵 东京 01'), '东京 01');
assert.equal(nodeLabel('东京 01 🇯🇵'), '东京 01');
assert.equal(nodeLabel('🇯🇵'), 'JP');
assert.equal(nodeLabel('🇭🇰 🇯🇵'), '🇭🇰 🇯🇵');
assert.equal(nodeLabel('⭐ Tokyo 🎉'), '⭐ Tokyo 🎉');
assert.equal(nodeLabel('🇿🇿'), '🇿🇿');
assert.equal(nodeLabel('🇭🇰 HK → 🇯🇵 JP'), '🇭🇰 HK → JP');
assert.equal(nodeLabel('🇭🇰 → 🇯🇵'), '🇭🇰 → JP');
assert.equal(nodeLabel('  unchanged  '), '  unchanged  ');

for (const [style, server, exit, main, overlay = '', split = false] of [
  ['bubble', 'SG', 'JP', 'jp', 'sg'], ['both', 'sG', 'jP', 'jp', 'sg', true],
  ['bubble', 'jp', 'JP', 'jp'], ['both', 'JP', 'jp', 'jp'],
  ['server', 'SG', 'JP', 'sg'], ['exit', 'SG', 'JP', 'jp'],
  ['server', '', 'JP', 'jp'], ['exit', 'SG', '', 'de'],
  ['both', 'SG', '', 'sg'], ['bubble', '', 'JP', 'jp'],
  ['both', '', '', 'de'], ['bubble', 'ZZ', 'XX', 'de'],
  ['both', '../../sg', 'JP', 'jp'], ['bubble', ' US ', 'GB', 'gb', 'us'],
  ['unknown', 'SG', 'JP', 'jp', 'sg']
]) {
  assert.deepEqual(flagCountries('DE-01', server, exit, style), {main, server: overlay, split});
}
assert.deepEqual(flagCountries('Unknown', '', '', 'both'), {main: '', server: '', split: false});
console.log('PASS flag modes, equal countries, absent measurements and invalid paths');

const dir = path.join(root, 'resources/rawfile/node-flags');
const files = fs.readdirSync(dir).filter(name => name.endsWith('.svg'));
assert.equal(files.length, 249);
assert.ok(fs.readFileSync(path.join(dir, 'LICENSE.txt'), 'utf8').includes('HatScripts'));
for (const file of files) {
  assert.match(file, /^[a-z]{2}\.svg$/);
  const key = file.slice(0, 2);
  assert.equal(flagCountries('', key.toUpperCase(), '', 'server').main, key);
  assert.equal(flagCountries('', '', key.toUpperCase(), 'exit').main, key);
  const flag = String.fromCodePoint(...[...key].map(c => 0x1f1e6 + c.charCodeAt(0) - 97));
  assert.equal(nodeRegion(flag), key);
  assert.equal(nodeLabel(flag + ' Sample'), 'Sample');
  const svg = fs.readFileSync(path.join(dir, file), 'utf8');
  assert.match(svg, /^<svg [^>]+viewBox="0 0 512 512"/);
  assert.doesNotMatch(svg, /href=|data:|on\w+=|url\(|<(?!svg|g|circle|path|rect|\/)/i);
}
console.log('NodeRegion passed ' + count + ' label cases and all ' + files.length + ' offline flags.');
