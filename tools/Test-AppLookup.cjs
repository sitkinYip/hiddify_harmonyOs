// PowerShell: & .\tools\harmonyos-windows\scripts\Use-DevEco.ps1
//             node .\tools\Test-AppLookup.cjs
// Exercise the public offline directory and synthetic snapshots only.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
if (!process.env.DEVECO_SDK_HOME) throw Error('Run Use-DevEco.ps1 first.');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const source = name => fs.readFileSync(path.join(__dirname,
  '../entry/src/main/ets/settings', name + '.ets'), 'utf8');
function load(name, modules = {}) {
  const script = ts.transpileModule(source(name), {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText;
  const exports = {};
  new Function('exports', 'require', script)(exports, id => {
    assert.ok(Object.hasOwn(modules, id), 'Unexpected dependency ' + id);
    return modules[id];
  });
  return exports;
}

const known = load('KnownApps');
const catalog = load('AppCatalog', {
  './SettingsStore': {},
  '@kit.AbilityKit': {}, '@kit.ArkTS': {}, '@kit.ArkData': {}, '@kit.CoreFileKit': {}
});
const { appInputs, findApps, lookupApp, resolveApps } = load('AppLookup', {
  './KnownApps': known, './AppCatalog': catalog
});
const star = 'com.sitkin.starward';
const a = { bundleName: 'org.example.A', label: '同名', iconData: 'synthetic' };
const b = { bundleName: 'org.example.B', label: '同名' };
const c = { bundleName: 'org.example.C', label: 'Example App' };
const snapshot = [a, b, c];
const selected = 'org.example.Unknown_1';
const ids = list => list.map(app => app.bundleName);
const resolve = (draft, list = []) => resolveApps(list, draft);

const offline = findApps([], [], '', false);
assert.ok(offline.length > 0);
assert.equal(offline.length, known.KNOWN_APPS.length);
assert.equal(new Set(ids(offline)).size, offline.length);
for (const app of known.KNOWN_APPS) {
  for (const name of [app.label, ...app.aliases]) {
    const result = resolve(name);
    assert.ok(result.bundles.includes(app.bundleName) || ids(result.candidates).includes(app.bundleName),
      'Unresolvable name ' + name);
  }
}
assert.deepEqual(ids(findApps([], [], '  sTArW ', false)), [star]);
assert.deepEqual(resolve('Starward， 赴星之约；' + star).bundles, [star]);
assert.deepEqual(resolve('starw').bundles, []);
assert.deepEqual(resolve('  org.example.a org.example.b,\r\n' + selected + ';Starward').bundles,
  ['org.example.a', 'org.example.b', selected, star]);
assert.deepEqual(appInputs('Example App, a.b\tc.d\n a.b '), ['Example App', 'a.b', 'c.d']);
assert.deepEqual(resolve('Example App\n' + selected, snapshot).bundles, [c.bundleName, selected]);
assert.deepEqual(resolve('同名', [a]).bundles, [a.bundleName]);
assert.deepEqual(resolve('同名\n' + selected, snapshot),
  { bundles: [], unresolved: '同名', candidates: [a, b] });
assert.deepEqual(resolve('Example App\n不认识', snapshot),
  { bundles: [], unresolved: '不认识', candidates: [] });
assert.deepEqual(resolve('bad..bundle', snapshot).bundles, []);
const weather = { bundleName: 'org.example.weather', label: 'One.Weather' };
const duplicate = { bundleName: 'org.example.other', label: weather.label };
const namedById = { bundleName: 'One.Weather', label: 'Another App' };
const labelledAsStar = { bundleName: 'org.example.alt', label: star };
assert.deepEqual(findApps([weather], [], weather.label, false), [weather]);
assert.deepEqual(resolve(weather.label, [weather]).bundles, [weather.bundleName]);
assert.deepEqual(resolve(weather.label, [weather, duplicate]),
  { bundles: [], unresolved: weather.label, candidates: [weather, duplicate] });
assert.deepEqual(resolve(weather.label, [weather, namedById]).bundles, [namedById.bundleName]);
assert.deepEqual(resolve('one.weather', [weather, namedById]).bundles, [weather.bundleName]);
assert.deepEqual(resolve(star, [labelledAsStar]).bundles, [star]);
assert.deepEqual(resolve(star.toUpperCase(), [labelledAsStar]).bundles, [labelledAsStar.bundleName]);
assert.deepEqual(resolve('One.Weather\n' + selected, [weather]).bundles, [weather.bundleName, selected]);
assert.deepEqual(resolve('One.Weather').bundles, ['One.Weather']);
assert.deepEqual(resolve('Org.Example.Case', [{ bundleName: 'org.example.case', label: 'org.example.case' }]).bundles,
  ['Org.Example.Case']);
assert.deepEqual(findApps(snapshot, [], '', false), snapshot);
assert.deepEqual(findApps(snapshot, [], 'Starward', false), []);
assert.deepEqual(resolve('Starward', snapshot).bundles, [star]);
assert.deepEqual(ids(findApps(snapshot, [star, selected], '赴星', true)), [star]);
assert.deepEqual(ids(findApps(snapshot, [selected], '', true)), [selected]);
assert.deepEqual(findApps(snapshot, [a.bundleName], '同名', true), [a]);
const raw = { bundleName: star, label: star, iconData: 'original' };
const relabelled = findApps([raw], [], '赴星', false)[0];
assert.equal(relabelled.iconData, raw.iconData);
assert.equal(relabelled.label, '赴星之约');
assert.equal(raw.label, star);

// Personal names are local overrides. Editing or removing one must not
// modify the snapshot, lose artwork or permanently hide the original name.
const launcher = { bundleName: star, label: 'Localized title', iconData: 'launcher art' };
const renamed = { bundleName: star, label: 'My Stars' };
const extra = { bundleName: selected, label: 'My Notes' };
const custom = [renamed, extra];
const display = { ...renamed, iconData: launcher.iconData };
for (const input of ['Localized title', 'my stars', 'Starward', '赴星之约', star]) {
  assert.deepEqual(findApps([launcher], [], input, false, custom), [display]);
  assert.deepEqual(lookupApp([launcher], custom, '  ' + input + '  '), [display]);
  assert.deepEqual(resolveApps([launcher], input, custom).bundles, [star]);
}
assert.deepEqual(findApps([launcher], [], 'my st', false, custom), [display]);
assert.deepEqual(lookupApp([launcher], custom, 'my st'), []);
assert.deepEqual(findApps([launcher], [star, selected], '', false, custom), [display, extra]);
assert.deepEqual(findApps([launcher], [selected], '', true, custom), [extra]);
assert.deepEqual(lookupApp([launcher], custom, selected), [extra]);
assert.deepEqual(lookupApp([launcher], custom, extra.label), [extra]);
assert.deepEqual(resolveApps([launcher], 'My Notes\nMy Stars\nStarward', custom).bundles, [selected, star]);
const offlineCustom = findApps([], [], '', false, custom);
assert.equal(offlineCustom.length, offline.length + 1);
assert.equal(new Set(ids(offlineCustom)).size, offlineCustom.length);
assert.deepEqual(findApps([], [], '赴星之约', false, custom), [renamed]);
assert.deepEqual(findApps([launcher], [], '', false, []), [launcher]);
assert.deepEqual(lookupApp([launcher], [], 'My Stars'), []);
assert.deepEqual(lookupApp([], [], extra.label), []);
assert.deepEqual(lookupApp([], [], '  ' + selected + '\n'), [{ bundleName: selected, label: selected }]);
assert.deepEqual(lookupApp([], [], '  '), []);
assert.deepEqual(lookupApp([], [], 'invalid..name'), []);
assert.deepEqual(lookupApp([], [], 'com.' + 'z'.repeat(125)), []);
assert.equal(launcher.label, 'Localized title');

const sameAsInstalled = { bundleName: selected, label: c.label };
const sameAsKnown = { bundleName: selected, label: 'STARWARD' };
const sameAsId = { bundleName: a.bundleName, label: selected };
const sameAsPersonal = { bundleName: c.bundleName, label: extra.label };
assert.deepEqual(lookupApp([c], [sameAsInstalled], c.label), [c, sameAsInstalled]);
assert.deepEqual(resolveApps([c], c.label, [sameAsInstalled]),
  { bundles: [], unresolved: c.label, candidates: [c, sameAsInstalled] });
assert.deepEqual(ids(lookupApp([c], [sameAsKnown], 'Starward')).sort(), [selected, star].sort());
assert.deepEqual(ids(resolveApps([c], 'Starward', [sameAsKnown]).candidates).sort(), [selected, star].sort());
assert.deepEqual(lookupApp([sameAsId], [extra], selected), [extra]);
assert.deepEqual(lookupApp([sameAsId], [extra], selected.toUpperCase()), [sameAsId]);
assert.deepEqual(lookupApp([], [extra, sameAsPersonal], extra.label), [extra, sameAsPersonal]);
assert.deepEqual(findApps([], [selected], extra.label, true, [extra, sameAsPersonal]), [extra]);
assert.deepEqual(lookupApp([], [sameAsPersonal], extra.label), [sameAsPersonal]);
assert.deepEqual(ids(lookupApp([a, b], [{ bundleName: a.bundleName, label: 'My A' }], a.label)),
  [a.bundleName, b.bundleName]);
assert.deepEqual(ids(findApps([a], [], '', false, [sameAsId, sameAsId])), [a.bundleName]);
console.log('AppLookup passed: offline names, personal overrides, aliases, manual IDs, collisions and synced filtering.');
