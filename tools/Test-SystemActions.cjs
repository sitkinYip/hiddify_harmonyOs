const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const root = path.join(__dirname, '../entry/src/main');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
let now = 42000;
const clock = { now: () => now };
const values = new Map();
const application = { setOrCreate: (key, value) => values.set(key, value), get: key => values.get(key),
  delete: key => values.delete(key) };
const published = [];
const cancelled = [];
const events = new Map();
let active = false;
let publishError = 0;
const ticket = require('node:crypto').randomUUID();
const store = new Map([['/private/hdy-switch-15', ticket]]);
const context = {applicationInfo: {name:'org.example'}, getApplicationContext: () => ({filesDir:'/private'})};
const flush = () => new Promise(resolve => setImmediate(resolve));
function hold() {
  let release;
  const promise = new Promise(resolve => { release = resolve; });
  return {promise, release};
}
// Keep the system-owned live view distinct from the app's regular status notice.
// Exercise the actual TransferTask adapter, including callbacks before its start promise settles.
const tasks = { starts: [], stops: [], updates: [], listeners: new Set(), current: undefined, overlaps: 0 };
const lifecycle = {continuousTaskCancel:tasks.listeners, continuousTaskSuspend:new Set(), continuousTaskActive:new Set()};
function dismissTask() {
  const id = tasks.current.continuousTaskId;
  tasks.current = undefined;
  for (const listener of tasks.listeners) listener({ id, reason: 1, detailedReason: 3 });
}
const api = {
  '@kit.BackgroundTasksKit': { backgroundTaskManager: {
    getAllContinuousTasks: async () => tasks.current ? [{...tasks.current, backgroundModes:['dataTransfer']}] : [],
    on: (event, listener) => lifecycle[event].add(listener),
    off: (event, listener) => lifecycle[event].delete(listener),
    async startBackgroundRunning(ctx, modes, home) {
      if (active || tasks.current) tasks.overlaps++;
      const id = tasks.starts.push({ctx, modes, home});
      if (tasks.rejectStart) throw {code:9800005};
      const task = tasks.current = {continuousTaskId:id, notificationId:900 + id};
      if (tasks.opening) await tasks.opening.promise;
      return task;
    },
    async stopBackgroundRunning(ctx, id) {
      tasks.stops.push(id);
      if (tasks.closing) await tasks.closing.promise;
      if (tasks.stopError) throw {code:9800004};
      if (id === tasks.current?.continuousTaskId) tasks.current = undefined;
    }
  } },
  '@kit.PerformanceAnalysisKit': { hilog: {info() {}, warn() {}} },
  '@kit.BasicServicesKit': {deviceInfo:{apiAvailable: () => false}},
  '@kit.AbilityKit': {
    AbilityConstant: { REASON_MESSAGE_DESKTOP_SHORTCUT: 'shortcut' },
    wantConstant: { Params: { LAUNCH_REASON_MESSAGE: 'ohos.params.launchReasonMessage' } },
    wantAgent: {
      OperationType: { START_ABILITY: 1, SEND_COMMON_EVENT: 4 },
      WantAgentFlags: { UPDATE_PRESENT_FLAG: 4, CONSTANT_FLAG: 5 },
      getWantAgent: async opt => opt.wants[0],
      cancel: async () => {
        const delay = tasks.cancelOnce;
        if (delay) {
          tasks.cancelOnce = undefined;
          await delay.promise;
        }
      }
    }
  },
  '@kit.ArkTS': {util:{generateRandomUUID:require('node:crypto').randomUUID}},
  '../vpn/VpnChannel': {
    listen: async (bundle, event, fn) => {events.set(event, fn); return event;},
    unlisten: event => {events.delete(event);}
  },
  '@kit.CoreFileKit': {fileIo:{readTextSync:file => store.get(file)}},
  '@kit.FormKit': {formInfo:{FormParam:{IDENTITY_KEY:'formId'}}},
  '@kit.NotificationKit': { notificationManager: {
    getActiveNotifications: async () => active ? [published.at(-1)] : [],
    publish: async opt => {
      if (opt.notificationSlotType === 4) {
        tasks.updates.push(opt);
        if (tasks.updating) await tasks.updating.promise;
        if (opt.id !== tasks.current?.notificationId) throw {code:1600007};
        if (tasks.rejectUpdate) throw {code:1600014};
        return;
      }
      if (tasks.current) tasks.overlaps++;
      if (publishError) throw {code:publishError};
      if (!active && opt.updateOnly) throw {code:1600007};
      active = true;
      published.push(opt);
    }, cancel: async id => { active = false; cancelled.push(id); },
    SlotType: { SERVICE_INFORMATION: 2, LIVE_VIEW: 4 },
    ContentType: { NOTIFICATION_CONTENT_BASIC_TEXT: 3, NOTIFICATION_CONTENT_SYSTEM_LIVE_VIEW: 8 }
  } }
};
function load(src, bindings = {}) {
  const exports = {};
  const code = ts.transpileModule(src, { compilerOptions: { target: ts.ScriptTarget.ES2021,
    module: ts.ModuleKind.CommonJS } }).outputText;
  new Function('exports', 'require', 'Date', 'AppStorage', ...Object.keys(bindings), code)(
    exports, name => api[name], clock, application, ...Object.values(bindings));
  return exports;
}
const { receiveSystemAction, takeSystemAction } = load(read('ets/switchform/SystemActions.ets'));
api['./TransferTask'] = load(read('ets/notifications/TransferTask.ets'));
const { TunnelNotice } = load(read('ets/notifications/TunnelNotice.ets'));
const profile = JSON.parse(read('resources/base/profile/shortcuts_config.json'));
const index = read('ets/pages/Index.ets');
const method = index.slice(index.indexOf('  private handleSystemAction()'), index.indexOf('  private pageVisibility()'));
const { Page } = load('export class Page { ' + method + ' }', {
  takeSystemAction, HdyCoreState: {Loading: 0, Ready: 1}, VpnState: {Idle:0, Starting:1, Connected:2, Stopping:3,
    Failed:4, Reloading:5, Blocked:6, Unconfirmed:7}
});
let toggles = 0;
const page = Object.assign(new Page(), { visible: true, active: true, coreStatus: 1, lastSystemToggle: 0, switching: -2,
  controller: { noticeMatches: session => session === 'current' }, vpnStatus: 0,
  toggleVpn: () => { toggles++; }, shouldHold: () => false, toast() {} });
const shortcut = { launchReasonMessage: 'shortcut' };
const params = profile.shortcuts.map(item => item.wants[0].parameters);
assert.deepEqual(params.map(item => item.hdyAction), ['connect', 'disconnect', 'toggle']);
assert.doesNotMatch(read('module.json5'), /ShortcutAbility/);
assert.ok(profile.shortcuts.every(item => item.wants.length === 1 && item.wants[0].abilityName === 'EntryAbility'));
for (const item of profile.shortcuts) {
  const asset = fs.readFileSync(path.join(root, 'resources/base/media', item.icon.slice(7) + '.png'));
  assert.equal(asset.readUInt32BE(16), 1024);
  assert.equal(asset.readUInt32BE(20), 1024);
  assert.equal(asset[25], 6); // RGBA, transparent launcher margins
}
for (const parameters of params) {
  assert.equal(receiveSystemAction({}, {parameters}, {}), false);
  const desktop = {...parameters, 'ohos.aafwk.param.callerBundleName':'com.ohos.sceneboard'};
  assert.equal(receiveSystemAction({}, {parameters:desktop, deviceId:'remote'}, shortcut), false);
  assert.equal(receiveSystemAction({}, {parameters:{...parameters,'ohos.aafwk.param.callerBundleName':'other'}}, {}), false);
  assert.ok(receiveSystemAction({}, {parameters:desktop}, {}));
  assert.equal(takeSystemAction().op, parameters.hdyAction);
  assert.ok(receiveSystemAction({}, {parameters:{...parameters,'ohos.params.launchReasonMessage':'shortcut'}}, {}));
  assert.equal(takeSystemAction().op, parameters.hdyAction);
  assert.equal(receiveSystemAction({}, {parameters, uri:'test://external'}, shortcut), false);
  assert.ok(receiveSystemAction({}, {parameters}, shortcut));
  assert.equal(takeSystemAction().op, parameters.hdyAction);
  assert.equal(takeSystemAction(), undefined);
}
assert.equal(receiveSystemAction({}, {parameters:{hdyCard:'15', hdyTicket:'wrong'}}, {}), false);
const router = {parameters: {params: JSON.stringify({hdyCard:'15', hdyTicket:ticket}), formId:'15'}};
const call = {parameters: {params: JSON.stringify({method:'hdySwitch', hdyCard:'15', hdyTicket:ticket, hdyOp:'connect'})}};
assert.equal(receiveSystemAction(context, call, {}), false);
assert.equal(takeSystemAction(), undefined);
assert.equal(receiveSystemAction(context, {parameters:{...router.parameters,formId:'25'}}, {}), false);
assert.ok(receiveSystemAction(context, router, {}));
assert.equal(receiveSystemAction(context, {}, {}), false);
assert.equal(takeSystemAction().op, 'toggle');
store.clear();
assert.equal(receiveSystemAction(context, router, {}), false);
assert.ok(receiveSystemAction({}, {parameters:params[2]}, shortcut));
now += 16000;
assert.equal(takeSystemAction(), undefined);
function act(parameters) {
  now += 1000;
  receiveSystemAction({}, {parameters}, shortcut);
  page.handleSystemAction();
  page.handleSystemAction();
}
Object.assign(page, {tab:1, section:'proxyLocal'});
act(params[1]);
assert.equal(toggles, 0);
assert.equal(page.tab, 0);
assert.equal(page.section, '');
Object.assign(page, {tab:1, section:'inbound', connections:true, leakTest:true, networkPage:true});
act(params[0]);
assert.equal(toggles, 1);
assert.equal(page.tab, 0);
assert.equal(page.section, 'inbound');
assert.equal(page.connections || page.leakTest || page.networkPage, false);
page.vpnStatus = 2;
Object.assign(page, {tab:1, section:'rule'});
act(params[0]);
assert.equal(page.section, 'rule');
assert.equal(page.tab, 0);
Object.assign(page, {tab:1,section:'dns'});
act({ hdyNoticeStop: 'stale' });
assert.equal(page.tab, 1);
assert.equal(toggles, 1);
act({ hdyNoticeStop: 'current' });
assert.equal(page.tab, 0);
assert.equal(page.section, 'dns');
assert.match(index, /if \(this.tab === 1 \|\| this.section.length > 0\)/);
assert.match(index, /\.visibility\(this.tab === 1 .*Visibility.None\)/);
assert.equal(toggles, 2);
page.shouldHold = () => true;
act({ hdyNoticeStop: 'current' });
act(params[1]);
act(params[2]);
assert.equal(toggles, 2);
page.shouldHold = () => false;
page.visible = false;
page.tab = 1;
act(params[2]);
assert.equal(page.tab, 1);
assert.equal(toggles, 2);
page.visible = true;
page.handleSystemAction();
assert.equal(page.tab, 0);
assert.equal(toggles, 3);
page.vpnStatus = 2;
receiveSystemAction({}, {parameters:params[2]}, shortcut);
page.handleSystemAction();
assert.equal(toggles, 3);
now += 500;
receiveSystemAction({}, {parameters:params[1]}, shortcut);
page.handleSystemAction();
assert.equal(toggles, 4);
page.visible = false;
act(params[2]);
act({hdyNoticeStop:'old'});
page.visible = true;
page.handleSystemAction();
assert.equal(toggles, 5);
assert.equal(takeSystemAction(), undefined);
Object.assign(page, {sheetVisible:true, vpnStatus:0});
act(params[0]);
assert.equal(toggles, 5);
assert.equal(page.sheetVisible, true);
console.log('PASS system shortcuts, widget ticket, stale sessions, foreground dispatch, hold to disconnect');
(async () => {
  const notice = new TunnelNotice();
  notice.enable('org.example', true, false, 'current');
  await notice.pending;
  assert.equal(published.length, 1);
  assert.equal(published[0].actionButtons[0].wantAgent.parameters.hdyNoticeStop, 'current');
  assert.equal(published[0].wantAgent.parameters, undefined);
  now += 4000;
  notice.sample(4096, 8192);
  await notice.pending;
  assert.equal(published[1].updateOnly, true);
  assert.equal(published[1].isUnremovable, true);
  assert.equal(published[1].isOngoing, true);
  assert.equal(published[1].autoDeletedTime, undefined);
  assert.match(published[1].content.normal.title, /1.0 KB\/s.*2.0 KB\/s/);
  assert.match(published[1].content.normal.text, /4.0 KB.*8.0 KB/);
  assert.doesNotMatch(JSON.stringify(published[1].content), /current|org.example/);
  now += 4000;
  notice.sample(0, 0);
  await notice.pending;
  assert.doesNotMatch(published[2].content.normal.title, /-/);
  await notice.close();
  assert.equal(events.size, 0);
  assert.deepEqual(cancelled, [published[0].id]);
  notice.enable('org.example', true, true, 'next');
  await notice.pending;
  assert.match(published.at(-1).content.normal.title, /本地代理/);
  assert.notEqual(published.at(-1).actionButtons[0].wantAgent.action, published[0].actionButtons[0].wantAgent.action);
  const remove = published.at(-1).removalWantAgent;
  assert.equal(published.at(-1).actionButtons.length, 1);
  const onEvent = events.get(remove.action);
  assert.equal(remove.abilityName, undefined);
  onEvent(remove);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(active, false);
  assert.equal(events.size, 0);
  notice.enable('org.example', true, true, 'next');
  now += 5000;
  notice.sample(1000, 1000);
  assert.equal(active, false);
  notice.enable('org.example', true, true, 'another');
  await notice.pending;
  assert.ok(active);
  onEvent(remove);
  assert.ok(active);
  events.get(published.at(-1).removalWantAgent.action)({parameters:{deleteReason:2}});
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(active, false);
  assert.equal(events.size, 0);
  notice.enable('org.example', true, true, 'retry');
  await notice.pending;
  publishError = 1600009;
  now += 4000;
  notice.sample(1,1);
  await notice.pending;
  const before = published.length;
  publishError = 0;
  now += 12000;
  notice.sample(2,2);
  await notice.pending;
  assert.equal(published.length, before + 1);
  publishError = 1600004;
  now += 4000;
  notice.sample(3,3);
  await notice.pending;
  publishError = 0;
  now += 12000;
  notice.sample(4,4);
  await notice.pending;
  assert.equal(published.length, before + 1);
  await notice.close();
  assert.equal(events.size, 0);
  for (const reason of [3, undefined, 'noCallback']) {
    notice.enable('org.example', true, true, 'remove-' + reason);
    await notice.pending;
    assert.ok(active);
    const count = published.length;
    active = false;
    if (reason !== 'noCallback') {
      events.get(published.at(-1).removalWantAgent.action)({parameters:{deleteReason:reason}});
      await new Promise(resolve => setImmediate(resolve));
    }
    now += 4000;
    notice.sample(111, 222);
    await notice.pending;
    now += 60000;
    notice.sample(123, 234);
    await notice.pending;
    assert.equal(active, false);
    assert.equal(published.length, count);
    await notice.close();
  }
  console.log('PASS native retention flags, no re-post after removal, session hide, retry, revoked permission');
  console.log('PASS rate window and totals, counter reset, notification action, cancellation, proxy title');

  const enableVpn = session => notice.enable('org.example', true, false, session, context);
  const checkClosed = () => {
    assert.equal(tasks.overlaps, 0);
    for (const callbacks of Object.values(lifecycle)) assert.equal(callbacks.size, 0);
    assert.equal(tasks.current, undefined);
    assert.equal(active, false);
    assert.equal(events.size, 0);
  };
  assert.equal(tasks.starts.length, 0);
  notice.enable('org.example', false, false, 'disabled', context);
  notice.enable('org.example', true, true, 'proxy', context);
  await notice.pending;
  assert.equal(tasks.starts.length, 0);
  assert.match(published.at(-1).content.normal.title, /本地代理/);
  await notice.close();
  checkClosed();
  const regularCount = published.length;
  const regularCancels = cancelled.length;
  enableVpn('native');
  await notice.pending;
  assert.equal(tasks.starts.length, 1);
  assert.deepEqual(tasks.starts[0].modes, ['dataTransfer']);
  assert.equal(tasks.starts[0].ctx, context);
  assert.equal(tasks.starts[0].home.abilityName, 'EntryAbility');
  assert.equal(tasks.updates[0].actionButtons[0].wantAgent.parameters.hdyNoticeStop, 'native');
  assert.equal(tasks.updates[0].id, tasks.current.notificationId);
  now += 4000;
  notice.sample(4096, 8192);
  await flush();
  assert.equal(tasks.updates.length, 2);
  assert.match(tasks.updates[1].template.data.title, /1\.0 KB\/s.*2\.0 KB\/s/);
  assert.equal(published.length, regularCount);
  const staleCancel = [...tasks.listeners][0];
  dismissTask();
  await flush();
  checkClosed();
  enableVpn('native');
  now += 60000;
  notice.sample(10, 20);
  await flush();
  assert.equal(tasks.starts.length, 1);
  assert.equal(tasks.updates.length, 2);
  assert.equal(published.length, regularCount);
  enableVpn('reconnected');
  await notice.pending;
  staleCancel({id:1, reason:1});
  assert.equal(tasks.current.continuousTaskId, 2);
  assert.equal(tasks.updates.at(-1).actionButtons[0].wantAgent.parameters.hdyNoticeStop, 'reconnected');
  await notice.close();
  assert.deepEqual(tasks.stops, [2]);
  assert.equal(cancelled.length, regularCancels);
  checkClosed();
  // Some devices remove the live view without dispatching a cancellation event.
  // The rejected update must not fall through to a fresh regular notification.
  enableVpn('removed-without-event');
  await notice.pending;
  const beforeRemoval = tasks.updates.length;
  tasks.current = undefined;
  now += 4000;
  notice.sample(1024, 2048);
  await flush();
  now += 60000;
  notice.sample(4096, 8192);
  await flush();
  assert.equal(tasks.updates.length, beforeRemoval + 1);
  assert.equal(published.length, regularCount);
  checkClosed();
  console.log('PASS VPN live view excludes the regular notice, proxy bypass, hidden session and stale cancellation');

  for (const phase of ['opening', 'updating']) {
    const barrier = tasks[phase] = hold();
    enableVpn('cancel-' + phase);
    await flush();
    assert.ok(tasks.current);
    const pending = notice.pending;
    dismissTask();
    barrier.release();
    await pending;
    await flush();
    tasks[phase] = undefined;
    now += 4000;
    notice.sample(23, 42);
    await flush();
    assert.equal(published.length, regularCount);
    checkClosed();
  }
  tasks.opening = hold();
  enableVpn('stop-before-ready');
  await flush();
  const stopping = notice.close();
  tasks.opening.release();
  await stopping;
  tasks.opening = undefined;
  assert.equal(published.length, regularCount);
  checkClosed();
  for (const failure of ['rejectStart', 'rejectUpdate']) {
    const before = published.length;
    const starts = tasks.starts.length;
    tasks[failure] = true;
    if (failure === 'rejectUpdate') tasks.closing = hold();
    enableVpn(failure);
    if (tasks.closing) {
      await flush();
      assert.equal(published.length, before);
      tasks.closing.release();
    }
    await notice.pending;
    tasks.closing = undefined;
    tasks[failure] = false;
    assert.equal(tasks.current, undefined);
    assert.equal(published.length, before + 1);
    assert.equal(published.at(-1).actionButtons[0].wantAgent.parameters.hdyNoticeStop, failure);
    now += 4000;
    notice.sample(4096, 8192);
    await notice.pending;
    assert.equal(published.at(-1).updateOnly, true);
    assert.equal(tasks.starts.length, starts + 1);
    await notice.close();
    checkClosed();
  }
  assert.ok(tasks.updates.every(item => item.updateOnly && item.content.systemLiveView.typeCode === 8));
  console.log('PASS cancel during startup or update, disconnect before readiness, fallback after task release only');
  let pressed = 0;
  notice.enable('org.example', true, false, 'stop-through-event', context, () => pressed++);
  await notice.pending;
  const stop = tasks.updates.at(-1).actionButtons[0].wantAgent;
  assert.equal(stop.abilityName, undefined);
  const listener = events.get(stop.action);
  listener();
  assert.equal(pressed, 1);
  await notice.close();
  checkClosed();
  notice.enable('org.example', true, false, 'protected', context, () => pressed++, true);
  await notice.pending;
  listener();
  assert.equal(pressed, 1);
  assert.equal(tasks.updates.at(-1).actionButtons, undefined);
  await notice.close();
  checkClosed();
  console.log('PASS in-process notification disconnect, stale action isolation and protection hold');
  enableVpn('old-task');
  await notice.pending;
  const oldTask = tasks.current;
  const count = published.length;
  tasks.stopError = true;
  await notice.close();
  enableVpn('retry-while-old-task-alive');
  await notice.pending;
  await flush();
  assert.equal(tasks.current, oldTask);
  assert.equal(published.length, count);
  assert.equal(tasks.overlaps, 0);
  tasks.stopError = false;
  enableVpn('retry-release');
  await notice.pending;
  assert.ok(tasks.current && tasks.current !== oldTask);
  await notice.close();
  checkClosed();

  tasks.rejectStart = true;
  enableVpn('dismiss-regular');
  await notice.pending;
  const delay = tasks.cancelOnce = hold();
  events.get(published.at(-1).removalWantAgent.action)();
  await flush();
  let closed = false;
  const ending = notice.close().then(() => { closed = true; });
  await flush();
  assert.equal(closed, false);
  delay.release();
  await ending;
  enableVpn('next-regular');
  await notice.pending;
  await flush();
  assert.ok(active);
  assert.equal(tasks.overlaps, 0);
  await notice.close();
  checkClosed();
  console.log('PASS orphaned task recovery, no fallback overlap and serialized concurrent cleanup');

  // The text of every notification is a navigation target, including the
  // first modern task notification and all subsequent speed updates.
  const checkBody = want => {
    assert.deepEqual(want, {bundleName:'org.example', abilityName:'EntryAbility'});
    assert.equal(receiveSystemAction(context, want, {}), false);
    assert.equal(takeSystemAction(() => true), undefined);
  };
  for (const item of published.concat(tasks.updates)) checkBody(item.wantAgent);
  tasks.rejectStart = false;
  const manager = api['@kit.BackgroundTasksKit'].backgroundTaskManager;
  api['@kit.BasicServicesKit'].deviceInfo.apiAvailable = () => true;
  manager.BackgroundTaskMode = { MODE_DATA_TRANSFER: 1 };
  manager.BackgroundTaskSubmode = { SUBMODE_LIVE_VIEW_NOTIFICATION: 3 };
  manager.ContinuousTaskRequest = class {};
  const progress = [];
  manager.startContinuousTask = async (ctx, request) => {
    progress.push(request);
    const task = await manager.startBackgroundRunning(ctx, ['dataTransfer'], request.wantAgent);
    return task.continuousTaskId;
  };
  manager.updateDataTransferProgress = (_, request) => progress.push(request);
  const buttonsBefore = tasks.updates.length;
  const regularBefore = published.length;
  await notice.enable('org.example', true, false, 'managed', context, () => pressed++);
  checkBody(progress[0].wantAgent);
  now += 4000;
  notice.sample(4096, 8192);
  await flush();
  assert.equal(tasks.updates.length, buttonsBefore);
  assert.equal(progress.length, 2);
  checkBody(progress.at(-1).wantAgent);
  assert.equal(pressed, 1);
  await notice.close();
  checkClosed();
  await notice.enable('org.example', true, false, 'managed-held', context, () => pressed++, true);
  now += 4000;
  notice.sample(8192, 16384);
  await flush();
  checkBody(progress.at(-1).wantAgent);
  assert.equal(pressed, 1);
  assert.equal(tasks.updates.length, buttonsBefore);
  assert.equal(published.length, regularBefore);
  await notice.close();
  checkClosed();
  console.log('PASS body taps only open EntryAbility, only the current explicit button disconnects');
  const removed = [];
  notice.onRemoved = reason => removed.push(reason);
  for (const mode of ['suspend', 'system']) {
    await enableVpn('os-' + mode);
    const id = tasks.current.continuousTaskId;
    const before = tasks.starts.length;
    if (mode === 'suspend') {
      for (const cb of lifecycle.continuousTaskSuspend) cb({continuousTaskId:id, suspendState:true, suspendReason:4});
      assert.equal(tasks.current.continuousTaskId, id);
      assert.deepEqual(removed, []);
    } else {
      tasks.current = undefined;
      for (const cb of tasks.listeners) cb({id, reason:2, detailedReason:4});
      assert.deepEqual(removed, [4]);
    }
    await notice.close();
    checkClosed();
    await enableVpn('automatic-' + mode);
    notice.sample(9999, 1234);
    await flush();
    assert.equal(tasks.starts.length, before);
    assert.equal(published.length, regularBefore);
    await notice.close();
    notice.foreground();
    await enableVpn('os-' + mode);
    assert.equal(tasks.starts.length, before + 1);
    await notice.close();
    checkClosed();
  }
  console.log('PASS no restart or duplicate notice after OS enforcement until owner returns');
})().catch(err => { console.error(err); process.exitCode = 1; });
