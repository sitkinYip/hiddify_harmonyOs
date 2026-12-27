// Run Use-DevEco.ps1 first. No device, network, file writes or real timers.
// Execute the ArkTS scheduler, due policy and extension against a virtual clock.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const main = path.join(__dirname, '../entry/src/main');
const read = name => fs.readFileSync(path.join(main, name), 'utf8');
const manifest = ts.parseConfigFileTextToJson('module.json5', read('module.json5'));
assert.ifError(manifest.error);
const extensions = manifest.config.module.extensionAbilities.filter(item => item.name === 'RuleUpdateAbility');
assert.equal(extensions.length, 1);
const [declared] = extensions;
assert.equal(declared.type, 'workScheduler');
assert.equal(declared.exported, false);
assert.equal(declared.srcEntry, './ets/settings/RuleUpdateAbility.ets');
assert.ok(manifest.config.module.requestPermissions.some(p => p.name === 'ohos.permission.INTERNET'));

const hour = 3600000;
const start = 1750000000000;
const enabled = { cnDirect: true, blockAds: true, ruleUpdateHours: 24 };
const off = { ...enabled, ruleUpdateHours: 0 };
const tick = () => new Promise(resolve => setImmediate(resolve));
function gate() {
  let release;
  const wait = new Promise(resolve => { release = resolve; });
  return { wait, release };
}

function compile(file, source = read(file)) {
  const js = ts.transpileModule(source, {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText;
  const run = new Function('exports', 'require', 'setTimeout', 'clearTimeout', 'Date', js);
  return (imports, clock = {}) => {
    const result = {};
    run(result, id => imports[id], clock.arm, clock.clear,
      class extends Date { static now() { return clock.now; } });
    return result;
  };
}
const settings = compile('ets/settings/SettingsStore.ets')({});
const library = compile('ets/settings/BuiltinRules.ets')({'./SettingsStore':settings});
const schedule = compile('ets/settings/RuleSchedule.ets');
const worker = compile(declared.srcEntry);

function virtualClock() {
  const timers = new Map();
  let id = 0;
  const clock = {
    now: start,
    timers,
    arm(callback, ms) {
      timers.set(++id, { callback, at: clock.now + ms });
      return id;
    },
    clear(key) { timers.delete(key); },
    async advance(ms) {
      const end = clock.now + ms;
      for (let steps = 0; ; steps++) {
        assert.ok(steps < 1000, 'timer loop');
        const next = [...timers].sort((a, b) => a[1].at - b[1].at)[0];
        if (!next || next[1].at > end) break;
        timers.delete(next[0]);
        clock.now = next[1].at;
        next[1].callback();
        await tick();
      }
      clock.now = end;
      await tick();
    }
  };
  return clock;
}

function fixture() {
  const clock = virtualClock();
  const context = { applicationInfo: { name: 'org.example.test' } };
  const state = {
    context, clock, config: { ...enabled }, operations: [], reads: [], loads: 0,
    downloads: [], completed: [], calls: [], failure: new Set(), updates: 0, events: [],
    status: Object.fromEntries(settings.LIBRARY_GROUPS.map(group => [group,library.emptyStatus()]))
  };
  async function inspect() {
    if (state.holdRead) await state.holdRead;
    if (state.failure.has('read')) throw { code: 9700003 };
    return state.current;
  }
  const workScheduler = {
    NetworkType: { NETWORK_TYPE_ANY: 0, NETWORK_TYPE_WIFI: 2 },
    async getWorkStatus(id) {
      state.reads.push(id);
      const work = await inspect();
      if (!work || work.workId !== id) throw { code: 9700004 };
      return { ...work };
    },
    async obtainAllWorks() {
      state.reads.push('all');
      const work = await inspect();
      return work ? [{ ...work }] : [];
    },
    startWork(work) {
      state.operations.push('start');
      if (state.failure.has('start')) throw { code: 9700005 };
      state.current = { ...work };
    },
    stopWork(work, remove) {
      state.operations.push('stop');
      state.stopArgs = [work, remove];
      if (state.failure.has('stop')) throw { code: 9700003 };
      if (remove && state.current?.workId === work.workId) state.current = undefined;
    }
  };
  class WorkSchedulerExtensionAbility { context = context; }
  const imports = {
    '@kit.BackgroundTasksKit': { workScheduler, WorkSchedulerExtensionAbility },
    '../vpn/VpnChannel': {
      COMMAND: 'test.command', Signal: { RulesUpdated: 91 },
      notify: (...args) => state.events.push(args)
    },
    './SettingsStore': {
      ...settings,
      async loadSettings(ctx) {
        state.loads++;
        if (ctx !== context || state.failure.has('settings')) throw Error('settings unavailable');
        return { ...state.config };
      }
    },
    './BuiltinRules': {
      LIBRARY_UPDATED: '已更新',
      async updateLibrary(ctx, group, config, stopped) {
        state.calls.push(group);
        const status = state.status[group];
        if (ctx !== context || stopped() || !library.isLibraryDue(group, config, status, clock.now)) return '';
        state.downloads.push(group);
        if (state.onDownload) await state.onDownload(group, stopped);
        if (state.failure.has(group)) throw Error('synthetic failure');
        if (!stopped()) {
          status.checked = clock.now;
          state.completed.push(group);
          return state.currentVersion ? '已是最新' : '已更新';
        }
        return '';
      }
    }
  };
  const api = schedule(imports, clock);
  const Ability = worker({ ...imports, './RuleSchedule': api }, clock).default;
  state.ability = new Ability();
  assert.ok(state.ability instanceof WorkSchedulerExtensionAbility);
  state.api = api;
  state.scheduler = new api.RuleSchedule(() => { state.updates++; });
  state.expected = {
    workId: api.RULE_WORK_ID, bundleName: context.applicationInfo.name, abilityName: declared.name,
    isPersisted: true, isRepeat: true, repeatCycleTime: 6 * hour, networkType: 0
  };
  state.configure = (config, visible = true) => {
    state.config = { ...config };
    state.scheduler.configure(context, state.config, visible);
  };
  return state;
}

async function registration() {
  const t = fixture();
  assert.equal(await t.api.registeredWork(), undefined);
  for (const [config, expected] of [
    [{}, false], [{ cnDirect: true }, true], [{ blockAds: true }, true], [off, false],
    [{ cnDirect: false, blockAds: false, ruleUpdateHours: 720 }, false]
  ]) assert.equal(t.api.autoLibraries(config), expected);
  t.configure(enabled, false);
  await tick();
  assert.deepEqual(t.current, t.expected);
  assert.deepEqual(await t.api.registeredWork(), t.expected);
  assert.equal(t.clock.timers.size, 0);
  t.configure({ ...enabled, ruleUpdateHours: 120 });
  t.configure({ ...enabled, blockAds: false });
  await tick();
  assert.deepEqual(t.operations, ['start']);
  assert.equal(t.clock.timers.size, 1);
  t.configure(off);
  await tick();
  assert.deepEqual(t.operations, ['start', 'stop']);
  assert.deepEqual(t.stopArgs, [t.expected, true]);
  assert.equal(t.current, undefined);
  assert.equal(t.clock.timers.size, 0);

  for (const diff of [{}, { abilityName: 'Previous' }, { isPersisted: false }, { isRepeat: false },
    { repeatCycleTime: hour }, { networkType: 2 }]) {
    const existing = fixture();
    const previous = { ...existing.expected, ...diff };
    existing.current = previous;
    existing.configure(enabled);
    await tick();
    assert.deepEqual(existing.current, existing.expected, JSON.stringify(diff));
    assert.deepEqual(existing.operations, Object.keys(diff).length ? ['stop', 'start'] : []);
    if (existing.operations.length) assert.deepEqual(existing.stopArgs, [previous, true]);
  }
  const rapid = fixture();
  const pending = gate();
  rapid.holdRead = pending.wait;
  rapid.configure(enabled);
  rapid.configure(off);
  rapid.configure(enabled);
  await tick();
  assert.equal(rapid.reads.length, 1, 'OS registration changes must be serialized');
  pending.release();
  await tick();
  assert.deepEqual(rapid.current, rapid.expected);
  assert.equal(rapid.clock.timers.size, 1);
  console.log('PASS extension declaration, persisted work reuse, changed constraints, removal and rapid toggles');
}

async function registrationFailures() {
  for (const kind of ['start', 'stop']) {
    const t = fixture();
    if (kind === 'stop') t.current = { ...t.expected };
    t.failure.add(kind);
    const config = kind === 'start' ? enabled : off;
    t.configure(config);
    await tick();
    assert.deepEqual(t.operations, [kind]);
    if (kind === 'start') {
      await t.clock.advance(2500);
      assert.deepEqual(t.completed, ['cn', 'ads'], 'foreground fallback must survive scheduler failure');
    }
    t.failure.clear();
    t.configure(config);
    await tick();
    assert.deepEqual(t.operations, [kind, kind]);
    assert.deepEqual(t.current, kind === 'start' ? t.expected : undefined);
  }
  const unavailable = fixture();
  unavailable.failure.add('read');
  assert.equal(await unavailable.api.registeredWork(), undefined);
  unavailable.current = { ...unavailable.expected };
  unavailable.configure(off);
  await tick();
  unavailable.ability.onWorkStart(unavailable.expected);
  await tick();
  assert.deepEqual(unavailable.calls, [], 'an old OS job must respect disabled settings even if lookup failed');
  unavailable.failure.add('settings');
  unavailable.config = enabled;
  await unavailable.api.checkLibraries(unavailable.context);
  assert.deepEqual(unavailable.downloads, []);
  console.log('PASS failed registration and cancellation retry, unavailable settings and foreground fallback');
}

async function foreground() {
  const t = fixture();
  t.status.cn.checked = start + 2500 - 24 * hour;
  t.status.ads.checked = t.status.cn.checked + 15 * 60000;
  t.configure(enabled);
  await t.clock.advance(2499);
  assert.deepEqual(t.calls, []);
  t.configure({ ...enabled, theme: 'dark' });
  await t.clock.advance(1);
  assert.deepEqual(t.completed, ['cn'], 'unrelated UI changes must not reschedule the check');
  await t.clock.advance(15 * 60000 - 1);
  assert.deepEqual(t.completed, ['cn']);
  await t.clock.advance(1);
  assert.deepEqual(t.completed, ['cn', 'ads']);
  t.configure(enabled, false);
  const beforeHide = t.loads;
  await t.clock.advance(25 * hour);
  assert.equal(t.loads, beforeHide);
  assert.deepEqual(t.current, t.expected);
  t.configure(enabled);
  await t.clock.advance(2500);
  assert.deepEqual(t.completed, ['cn', 'ads', 'cn', 'ads']);
  assert.equal(t.updates, 3, 'one reload for two committed library generations in one batch');
  t.currentVersion = true;
  await t.clock.advance(25 * hour);
  assert.equal(t.updates, 3, 'a version check alone must not reload the proxy');
  t.scheduler.stop();
  assert.equal(t.clock.timers.size, 0);
  assert.deepEqual(t.current, t.expected, 'closing the UI must not unregister enabled background updates');

  const race = fixture();
  const pending = gate();
  race.onDownload = () => pending.wait;
  race.configure(enabled);
  await race.clock.advance(2500);
  assert.deepEqual(race.downloads, ['cn']);
  race.configure(enabled, false);
  race.configure(enabled, true);
  pending.release();
  await tick();
  assert.deepEqual(race.completed, [], 'a resumed UI must not revive an interrupted check');
  assert.equal(race.updates, 0);
  assert.deepEqual(race.downloads, ['cn']);
  race.configure({ ...enabled, cnDirect: false });
  await race.clock.advance(2500);
  assert.deepEqual(race.completed, ['ads']);
  console.log('PASS foreground startup, fifteen-minute checks, due boundaries, hiding and cancellation');
}

async function pageLifecycle() {
  const file = 'ets/pages/Index.ets';
  const source = read(file);
  assert.match(source, /@Watch\('pageVisibility'\)\s+private visible/);
  const methods = ['pageVisibility', 'aboutToDisappear'].map(name => {
    const match = source.match(new RegExp('^  (?:private )?' + name + '\\([\\s\\S]*?^  }', 'm'));
    assert.ok(match, name);
    return match[0];
  });
  const t = fixture();
  const { Page } = compile(file,
    'const desktopSession = { unbind() {} }; const HdyCoreState = { Ready: 1 }; export class Page {\n' + methods.join('\n') + '\n}')({}, t.clock);
  const page = Object.assign(new Page(), {
    active: true, visible: true, coreStatus: 0, config: t.config, ruleSchedule: t.scheduler,
    checkVersion() {}, motionPreference: { display() {}, stop() {} },
    handleSystemAction() {}, incoming() {}, scheduleUpdates() {}, inputContext: () => t.context,
    controller: { detach() {}, incidents: { onRecord() {} } }, clearDraft() {}
  });
  page.pageVisibility();
  assert.equal(t.clock.timers.size, 0, 'do not start foreground checks before core readiness');
  page.coreStatus = 1;
  page.pageVisibility();
  assert.equal(t.clock.timers.size, 1);
  page.visible = false;
  page.pageVisibility();
  await t.clock.advance(60 * 60000);
  assert.equal(t.loads, 0);
  page.visible = true;
  page.pageVisibility();
  await t.clock.advance(2500);
  assert.deepEqual(t.completed, ['cn', 'ads']);
  page.aboutToDisappear();
  assert.equal(page.controller.incidents.onRecord, undefined, 'a detached page cannot receive VPN incidents');
  assert.equal(t.clock.timers.size, 0);
  assert.deepEqual(t.current, t.expected);
  console.log('PASS page visibility and teardown hooks keep the foreground timer separate from persisted work');
}

async function independent() {
  const t = fixture();
  const run = () => t.api.checkLibraries(t.context);
  t.failure.add('cn');
  await run();
  assert.deepEqual(t.downloads, ['cn', 'ads']);
  assert.deepEqual(t.completed, ['ads']);
  t.failure.clear();
  t.status.cn.attempted = t.clock.now;
  await t.clock.advance(30 * 60000 - 1);
  await run();
  assert.deepEqual(t.downloads, ['cn', 'ads']);
  await t.clock.advance(1);
  await run();
  assert.deepEqual(t.completed, ['ads', 'cn']);
  const changed = fixture();
  changed.onDownload = () => { changed.config.blockAds = false; };
  await changed.api.checkLibraries(changed.context);
  assert.deepEqual(changed.calls, ['cn'], 'read committed settings again before the second library');
  changed.config = { ...enabled, cnDirect: false };
  await changed.api.checkLibraries(changed.context);
  assert.deepEqual(changed.completed, ['cn', 'ads']);
  changed.config = off;
  await changed.api.checkLibraries(changed.context);
  assert.deepEqual(changed.calls, ['cn', 'ads']);
  console.log('PASS independent failures, retry window and active settings re-read per library');
}

async function extension() {
  const t = fixture();
  const foreign = { ...t.expected, workId: t.expected.workId + 1 };
  t.ability.onWorkStart(foreign);
  t.ability.onWorkStop(foreign);
  await tick();
  assert.equal(t.loads, 0);
  const pending = gate();
  t.onDownload = () => pending.wait;
  t.ability.onWorkStart(t.expected);
  await tick();
  assert.deepEqual(t.downloads, ['cn']);
  t.ability.onWorkStop(t.expected);
  pending.release();
  await tick();
  assert.deepEqual(t.completed, []);
  assert.deepEqual(t.events, []);
  assert.deepEqual(t.calls, ['cn']);
  t.onDownload = undefined;
  t.ability.onWorkStart(t.expected);
  t.ability.onWorkStop(foreign);
  await tick();
  assert.deepEqual(t.completed, ['cn', 'ads']);
  assert.deepEqual(t.events, [['org.example.test', 'test.command', '', 91]]);
  t.config = off;
  t.ability.onWorkStart(t.expected);
  await tick();
  assert.deepEqual(t.calls, ['cn', 'cn', 'ads']);
  assert.equal(t.events.length, 1);
  const overlap = fixture();
  const blocked = gate();
  let oldCancelled;
  overlap.onDownload = (_group, stopped) => {
    oldCancelled = stopped;
    return blocked.wait;
  };
  overlap.ability.onWorkStart(overlap.expected);
  await tick();
  assert.equal(oldCancelled(), false);
  overlap.onDownload = undefined;
  overlap.ability.onWorkStart(overlap.expected);
  assert.equal(oldCancelled(), true);
  await tick();
  blocked.release();
  await tick();
  assert.deepEqual(overlap.completed, ['cn', 'ads']);
  assert.equal(overlap.events.length, 1);
  console.log('PASS extension work ID, cancellation, no stale publication, restart and disabled jobs');
}

async function mainTest() {
  const regional = fixture();
  regional.configure({...enabled, blockAds:false, routeRegion:'other'});
  await regional.clock.advance(3000);
  assert.deepEqual(regional.downloads,[]);
  regional.configure({...enabled, blockAds:false, routeRegion:'ir',systemDirect:true});
  await regional.clock.advance(3000);
  assert.deepEqual(regional.downloads,['system','ir']);
  regional.configure({...enabled, blockAds:false, routeRegion:'id',systemDirect:true,
    rules:[{enabled:true,ruleSets:['geoip-br.srs']}]});
  await regional.clock.advance(3000);
  assert.deepEqual(regional.downloads,['system','ir','id','br']);
  regional.scheduler.stop();
  await registration();
  await registrationFailures();
  await foreground();
  await pageLifecycle();
  await independent();
  await extension();
}
mainTest().catch(error => { console.error(error); process.exitCode = 1; });
