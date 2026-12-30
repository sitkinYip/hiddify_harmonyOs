// Use-DevEco.ps1, then node tools/Test-TransferTask.cjs. All services and clocks are local fakes.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
function compile(file) {
  const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets', file), 'utf8');
  return ts.transpileModule(source, { compilerOptions: {
    target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS
  } }).outputText;
}
const js = compile('notifications/TransferTask.ets');
const noticeJs = compile('notifications/TunnelNotice.ets');
const incidentsJs = compile('vpn/VpnIncidents.ets');
const flush = () => new Promise(resolve => setImmediate(resolve));
const gate = () => {
  let release;
  const promise = new Promise(resolve => { release = resolve; });
  return { promise, release };
};
function simulation() {
  const context = { applicationInfo: { name: 'test.local' } };
  const stopAgent = { kind: 'stop' };
  const s = { now: 0, starts: [], stops: [], actions: [], publications: [], cancelledAgents: [],
    watchers: new Set(), paused: new Set(), active: new Set(), logs: [], cancelled: 0, errors: [], progressAttempts: [] };
  const listeners = {continuousTaskCancel:s.watchers, continuousTaskSuspend:s.paused, continuousTaskActive:s.active};
  const failure = code => { throw Object.assign(new Error('PRIVATE'), { code }); };
  const tasks = {
    ContinuousTaskRequest: class {},
    BackgroundTaskMode: { MODE_DATA_TRANSFER:1 },
    BackgroundTaskSubmode: { SUBMODE_LIVE_VIEW_NOTIFICATION:3 },
    async startContinuousTask(ctx, request) {
      const id = s.starts.push({ctx, request});
      if (s.startGate) await s.startGate.promise;
      if (s.progressError) failure(s.progressError);
      s.progress.push({continuousTaskId:id, progressInfo:request.progressInfo, wantAgent:request.wantAgent});
      s.progressAttempts.push(id);
      return id;
    },
    async getAllContinuousTasks() {
      return s.list ?? [{notificationId:901, continuousTaskId:1, backgroundModes:['dataTransfer']}];
    },
    updateDataTransferProgress(ctx, progress) {
      s.progressAttempts.push(progress.continuousTaskId);
      if (s.progressError) failure(s.progressError);
      assert.equal(ctx, context);
      s.progress.push(progress);
    },
    on(event, fn) { if (s.subscribeError || event === s.rejectListener) failure(401); listeners[event].add(fn); },
    off(event, fn) { listeners[event].delete(fn); },
    async startBackgroundRunning(ctx, modes, agent) {
      const id = s.starts.push({ ctx, modes, agent });
      if (s.startGate) await s.startGate.promise;
      if (s.startError) failure(9800005);
      return { notificationId: 900 + id, continuousTaskId: s.noTaskId ? undefined : id };
    },
    async stopBackgroundRunning(ctx, id) {
      s.stops.push(id);
      if (s.stopGate) await s.stopGate.promise;
      if (s.stopError) failure(9800005);
    }
  };
  const notifications = {
    SlotType: { LIVE_VIEW: 4 }, ContentType: { NOTIFICATION_CONTENT_SYSTEM_LIVE_VIEW: 8 },
    async publish(request) {
      s.publications.push(request);
      if (s.updateGate) await s.updateGate.promise;
      if (s.errors.length) failure(s.errors.shift());
    }
  };
  const agents = {
    OperationType: { START_ABILITY: 1 }, WantAgentFlags: { CONSTANT_FLAG: 2 },
    async getWantAgent(config) {
      if (s.agentError) failure(401);
      return { kind: 'home', seq: s.actions.push(config) };
    },
    async cancel(agent) { s.cancelledAgents.push(agent); }
  };
  const log = (...args) => s.logs.push(args);
  const modules = {
    '@kit.BasicServicesKit': { deviceInfo: { apiAvailable: version => version === '26.0.1' && !!s.progress } },
    '@kit.AbilityKit': { wantAgent: agents }, '@kit.BackgroundTasksKit': { backgroundTaskManager: tasks },
    '@kit.NotificationKit': { notificationManager: notifications }, '@kit.PerformanceAnalysisKit': { hilog: { info: log, warn: log } }
  };
  const exports = {};
  new Function('exports', 'require', 'Date', js)(exports, name => modules[name], { now: () => s.now });
  s.task = new exports.TransferTask();
  s.start = (withButton = true) => s.task.start(context, withButton ? stopAgent : undefined, (reason, diagnostic) => {
    s.cancelled++;
    s.reason = reason;
    s.diagnostic = diagnostic;
  });
  s.suspend = (continuousTaskId, suspendReason = 4) =>
    [...s.paused].forEach(fn => fn({continuousTaskId, suspendState:true, suspendReason}));
  s.activate = id => [...s.active].forEach(fn => fn({id}));
  s.cancel = id => [...s.watchers].forEach(listener => listener({ id, reason: 1, detailedReason: 3 }));
  s.observe = () => {
    const files = new Map();
    const fileIo = {
      OpenMode: {WRITE_ONLY:1, CREATE:2, TRUNC:4},
      accessSync: path => files.has(path),
      readTextSync: path => files.get(path) ?? '',
      openSync: path => ({fd:path}),
      writeSync: (path, data) => { files.set(path,data); return data.length; },
      closeSync() {},
      renameSync: (temp,path) => {
        files.set(path,files.get(temp));
        files.delete(temp);
        s.journal = files.get(path);
      },
      unlinkSync: path => files.delete(path)
    };
    const logModule = {}, noticeModule = {};
    new Function('exports', 'require', incidentsJs)(logModule, () => ({ fileIo }));
    s.read = () => {
      const history = new logModule.VpnIncidents();
      history.open('/private');
      return history;
    };
    modules['./TransferTask'] = exports;
    modules['@kit.ArkTS'] = { util: {generateRandomUUID: () => 'PRIVATE'} };
    modules['../vpn/VpnChannel'] = { listen: async () => ({}), unlisten() {} };
    new Function('exports', 'require', 'Date', noticeJs)(noticeModule, name => modules[name], {now: () => s.now});
    s.incidents = s.read();
    s.notice = new noticeModule.TunnelNotice();
    s.notice.onRemoved = reason => s.incidents.noticeLost(reason);
    s.notice.onSuspension = (...args) => s.incidents.noticeSuspension(...args);
    s.enable = () => s.notice.enable('test.local', true, false, 'PRIVATE', context);
    s.progress = [];
  };
  s.advance = (ms, up, down) => { s.now += ms; s.task.sample(up, down); };
  s.check = () => {
    assert.equal(s.watchers.size, 0);
    assert.equal(s.paused.size + s.active.size, 0);
    assert.equal(s.actions.length, s.cancelledAgents.length);
    assert.ok(s.cancelledAgents.every(agent => agent.kind === 'home'));
    for (const action of s.actions) {
      assert.equal(action.actionType, agents.OperationType.START_ABILITY);
      assert.deepEqual(action.wants, [{bundleName:'test.local', abilityName:'EntryAbility'}]);
    }
    for (const progress of s.progress ?? []) {
      assert.equal(progress.wantAgent.kind, 'home');
      assert.doesNotMatch(progress.progressInfo.fileName, /断开/);
    }
    assert.doesNotMatch(JSON.stringify(s.logs), /PRIVATE|test\.local/);
    assert.ok(s.logs.every(line => line[1] === 'Hiddify'));
    for (const request of s.publications) {
      assert.ok(request.updateOnly);
      assert.equal(request.wantAgent.kind, 'home');
      if (request.actionButtons) {
        assert.equal(request.actionButtons.length, 1);
        assert.equal(request.actionButtons[0].title, '断开连接');
        assert.equal(request.actionButtons[0].wantAgent.kind, 'stop');
      }
      assert.equal(request.tapDismissed, false);
      assert.equal(request.notificationSlotType, 4);
      assert.equal(request.content.notificationContentType, 8);
      assert.equal(request.content.systemLiveView.typeCode, 8);
      assert.equal(request.template.name, 'downloadTemplate');
      assert.equal(request.template.data.title, request.content.systemLiveView.title);
      assert.equal(request.template.data.fileName, request.content.systemLiveView.text);
      assert.ok(!('progressValue' in request.template.data));
      assert.ok(!('autoDeletedTime' in request));
    }
  };
  return s;
}

(async () => {
  {
    const s = simulation();
    s.observe();
    await s.enable();
    s.suspend(1, 12);
    s.suspend(1, 12);
    s.activate(99);
    assert.equal(s.read().rows.length, 1);
    s.activate(1);
    s.activate(1);
    s.suspend(1, 4);
    for (const fn of s.watchers) fn({id:1, reason:2, detailedReason:12});
    await flush();
    const rows = s.read().rows;
    assert.equal(rows.length, 4);
    assert.match(rows[3].message, /负载过高.*暂停/);
    assert.match(rows[2].message, /恢复后台/);
    assert.match(rows[1].message, /速率过低.*暂停/);
    assert.match(rows[0].message, /进度更新超时.*取消/);
    assert.deepEqual(rows.map(r => [r.kind, r.level]), [[0,3], [0,3], [0,2], [0,3]]);
    for (const detail of ['请先添加订阅', '配置库暂时不可用', '暂时无法读取当前配置', '暂时无法读取连接设置']) {
      s.incidents.failure(detail + ' PRIVATE');
      assert.equal(s.read().rows[0].message, detail);
    }
    s.incidents.checksFailed();
    const warning = s.read().rows[0];
    assert.equal(warning.message, '节点测速暂未通过');
    assert.equal(warning.kind, 11);
    assert.equal(warning.level, 3);
    assert.doesNotMatch(s.journal, /PRIVATE|test\.local|[\u4e00-\u9fff]/);
    assert.ok(JSON.parse(s.journal).every(row => Object.keys(row).join(',') === 'at,code'));
    assert.equal(s.starts.length, 1);
    assert.equal(s.publications.length, 0);
    await s.notice.close();
  }
  for (const [code, pattern] of [[0,/用户移除了/], [9800005,/任务校验失败/],
    [9800006,/通知校验失败/], [1600007,/未找到 VPN 状态通知/], [201,/权限不足/]]) {
    const s = simulation();
    s.observe();
    await s.enable();
    if (!code) s.cancel(1);
    else s.progressError = code;
    s.now = 4500;
    s.notice.sample(3000, 6000);
    await flush();
    assert.equal(s.read().rows.length, 1);
    assert.match(s.read().rows[0].message, pattern);
    s.notice.foreground();
    await s.enable();
    assert.equal(s.starts.length, 1, 'diagnostic detail never reopens a hidden task');
    assert.equal(s.publications.length, 0);
    await s.notice.close();
  }
  console.log('PASS transfer task incident categories, persisted redaction and no repost');
  for (const managed of [true, false]) {
    const s = simulation();
    s.observe();
    if (!managed) s.progress = undefined;
    await s.enable();
    s.now = 4000;
    s.notice.sample(10, 20);
    await flush();
    s.now = 5000;
    s.notice.sample(11, 20); // activity, throttled before publish
    s.now = 9000;
    const emit = state => [...s.paused].forEach(fn => fn({continuousTaskId:1, suspendState:state,
      suspendReason:12, suspendMessage:{reason:11, message:'PRIVATE'}}));
    emit(true);
    emit(true);
    const row = s.read().rows[0];
    assert.deepEqual([row.age, row.progressAge, row.idle], [9,5,4]);
    assert.doesNotMatch(s.journal, /PRIVATE/);
    assert.equal(JSON.parse(s.journal)[0].code, 44);
    emit(false);
    s.activate(1);
    assert.equal(s.read().rows.length, 2);
    s.suspend(1,19);
    assert.ok(JSON.parse(s.journal).some(item => item.code === 45));
    assert.equal(s.starts.length,1);
    await s.notice.close();
    assert.equal(s.paused.size + s.active.size + s.watchers.size,0);
  }
  for (const managed of [true, false]) {
    const s = simulation();
    if (managed) s.progress = [];
    const transitions = [];
    s.task.onSuspension = (paused, reason) => transitions.push([paused, reason]);
    s.startGate = gate();
    const starting = s.start();
    await flush();
    s.suspend(1);
    s.activate(72);
    s.startGate.release();
    assert.equal(await starting, true);
    const attempts = () => managed ? s.progress.length : s.publications.length;
    const before = attempts();
    assert.equal(s.task.awaitingForeground, true);
    s.advance(5000, 1111, 2222);
    await flush();
    assert.equal(attempts(), before);
    assert.equal(s.cancelled, 0);
    assert.deepEqual(s.stops, []);
    const stale = [...s.paused][0];
    s.activate(1);
    s.suspend(42);
    assert.equal(s.task.awaitingForeground, false);
    s.advance(6000, 3333, 4444);
    await flush();
    assert.equal(attempts(), before + 1);
    assert.equal(s.starts.length, 1);
    s.suspend(1);
    await s.task.close();
    assert.deepEqual(s.stops, [1]);
    s.task.foreground();
    assert.equal(await s.start(), true);
    stale({continuousTaskId:2, suspendState:true, suspendReason:4});
    assert.equal(s.task.awaitingForeground, false);
    assert.deepEqual(transitions, [[true,4],[false,0],[true,4]]);
    await s.task.close();
    s.check();
  }
  {
    const s = simulation();
    assert.ok(await s.start());
    s.updateGate = gate();
    s.errors.push(1600007);
    s.advance(4000, 100, 200);
    await flush();
    s.suspend(1);
    s.updateGate.release();
    await flush();
    assert.equal(s.cancelled, 0);
    assert.deepEqual(s.stops, []);
    s.activate(1);
    s.advance(4000, 1024, 4096);
    await flush();
    assert.equal(s.publications.at(-1).id, 901);
    assert.equal(s.starts.length, 1);
    await s.task.close();
    s.check();
  }
  for (const [reason, detail, expected] of [[2,4,4], [2,12,12], [2,undefined,2], [1,3,0], [2,3,0]]) {
    const s = simulation();
    s.progress = [];
    assert.ok(await s.start());
    s.suspend(1);
    for (const fn of s.watchers) fn({id:1, reason, detailedReason:detail});
    await flush();
    assert.equal(s.reason, expected);
    assert.equal(s.diagnostic, reason === 1 ? 3 : expected);
    assert.equal(s.task.awaitingForeground, expected !== 0);
    assert.deepEqual(s.stops, []);
    s.check();
  }
  for (const reject of ['continuousTaskActive', 'continuousTaskSuspend']) {
    const s = simulation();
    s.rejectListener = reject;
    assert.ok(await s.start());
    await s.task.close();
    s.check();
  }
  console.log('PASS transfer suspension, original task activation, user/system cancellation and callback cleanup');
  {
    const s = simulation();
    s.progress = [];
    s.task.style = { speed: false, names: 'Example · North' };
    assert.equal(await s.start(), true);
    assert.equal(s.progress[0].progressInfo.title, 'VPN');
    assert.match(s.progress[0].progressInfo.fileName, /Example · North/);
    s.task.style = { speed: true, names: '' };
    s.advance(0, 0, 0);
    s.advance(4000, 4096, 8192);
    await flush();
    assert.doesNotMatch(s.progress.at(-1).progressInfo.fileName, /Example|North/);
    assert.match(s.progress.at(-1).progressInfo.title, /KB\/s/);
    await s.task.close();
    s.check();
  }
  {
    const s = simulation();
    s.progress = [];
    assert.equal(await s.start(), true);
    assert.deepEqual(s.starts[0].request.backgroundTaskModes, [1]);
    assert.deepEqual(s.starts[0].request.backgroundTaskSubmodes, [3]);
    assert.equal(s.starts[0].request.progressInfo.title, 'VPN · ↑ 0 B/s   ↓ 0 B/s');
    assert.equal(s.progress[0].continuousTaskId, 1);
    assert.equal(s.progress[0].wantAgent.kind, 'home');
    assert.equal(s.progress[0].progressInfo.fileName, '已上传 0 B    已下载 0 B');
    assert.equal(s.progress[0].progressInfo.progressValue, undefined);
    s.advance(0, 0, 0);
    s.advance(4000, 4096, 8192);
    await flush();
    assert.match(s.progress[1].progressInfo.title, /1\.0 KB\/s.*2\.0 KB\/s/);
    assert.equal(s.publications.length, 0);
    s.cancel(1);
    await flush();
    s.advance(10000, 0, 0);
    assert.equal(s.progress.length, 2);
    s.check();
    const held = simulation();
    held.progress = [];
    await held.start(false);
    assert.doesNotMatch(held.progress[0].progressInfo.fileName, /断开/);
    assert.equal(held.progress[0].wantAgent.kind, 'home');
    await held.task.close();
    held.check();
    console.log('PASS API 26.0.1 managed transfer always opens the app on body taps');
  }
  for (const withButton of [true, false]) {
    const s = simulation();
    s.progress = [];
    s.list = [{notificationId:953, continuousTaskId:1, backgroundModes:['dataTransfer']}];
    s.errors.push(202); // managed live view cannot be modified with notificationManager
    assert.ok(await s.start(withButton));
    await flush();
    s.advance(0, 0, 0);
    s.advance(4000, 4096, 8192);
    await flush();
    s.advance(4000, 8192, 16384);
    await flush();
    assert.equal(s.publications.length, 0);
    assert.equal(s.progress.length, 3);
    assert.match(s.progress[1].progressInfo.title, /1\.0 KB\/s.*2\.0 KB\/s/);
    assert.equal(s.cancelled, 0);
    assert.equal(s.stops.length, 0);
    await s.task.close();
    s.check();
  }
  console.log('PASS managed notification ID never used for system-only template updates');
  for (const managed of [false, true]) {
    const s = simulation();
    if (managed) s.progress = [];
    s.task.style = {names:'fixture-a',speed:true};
    assert.ok(await s.start());
    s.advance(0,0,0);
    s.advance(3000,0,0);
    await flush();
    const count = () => managed ? s.progress.length : s.publications.length;
    const base = count();
    s.task.style = {names:'fixture-a',speed:true};
    s.advance(3000,0,0);
    await flush();
    assert.equal(count(), base, 'same idle presentation');
    s.task.style = {names:'fixture-b',speed:true};
    s.advance(3000,0,0);
    await flush();
    assert.equal(count(),base+1);
    s.task.style = {names:'',speed:false};
    s.advance(3000,0,0);
    await flush();
    const visible = managed ? s.progress.at(-1).progressInfo : s.publications.at(-1).template.data;
    assert.equal(visible.title,'VPN');
    assert.doesNotMatch(visible.fileName,/fixture-/);
    await s.task.close();
    s.check();
  }
  {
    const s = simulation();
    s.progress = [];
    assert.ok(await s.start());
    s.advance(0, 0, 0);
    for (let second = 1; second <= 720; second++) {
      s.advance(1000, 0, 0);
      await flush();
    }
    assert.equal(s.starts.length, 1);
    assert.equal(s.progress.length, 13, 'initial view plus at most one unchanged view per minute');
    assert.ok(s.progress.every(p => p.continuousTaskId === 1 && !('progressValue' in p.progressInfo)));
    s.progressError = 9800005;
    s.advance(3000, 2, 4);
    await flush();
    assert.equal(s.cancelled, 1);
    assert.equal(s.publications.length, 0);
    s.check();
    const stalled = simulation();
    stalled.errors.push(1600014); // live template refused, rollback must precede any fallback
    stalled.stopError = true;
    assert.equal(await stalled.start(), false);
    assert.equal(stalled.cancelled, 1);
    stalled.check();
    console.log('PASS simulated 12-minute idle session, missing task and failed rollback suppress duplicate notices');
  }
  {
    const s = simulation();
    assert.deepEqual(await Promise.all([s.start(), s.start()]), [true, true]);
    assert.equal(s.starts.length, 1);
    assert.deepEqual(s.starts[0].modes, ['dataTransfer']);
    assert.deepEqual(s.actions[0].wants, [{ bundleName: 'test.local', abilityName: 'EntryAbility' }]);
    const initial = s.publications[0];
    assert.equal(initial.id, 901);
    assert.equal(initial.wantAgent, s.starts[0].agent);
    assert.equal(initial.actionButtons[0].wantAgent.kind, 'stop');
    s.advance(0, 0, 0);
    assert.equal(s.publications.length, 1);
    s.advance(3000, 1024, 2048);
    await flush();
    s.advance(2999, 2000, 4000);
    assert.equal(s.publications.length, 2);
    s.advance(1, 4096, 8192);
    await flush();
    assert.match(s.publications.at(-1).template.data.title, /↑ 1\.0 KB\/s.*↓ 2\.0 KB\/s/);
    assert.match(s.publications.at(-1).template.data.fileName, /4\.0 KB.*8\.0 KB/);
    s.advance(3000, 0, 0);
    await flush();
    assert.match(s.publications.at(-1).template.data.title, /↑ 0 B\/s.*↓ 0 B\/s/);
    s.cancel(77);
    assert.equal(s.cancelled, 0);
    const count = s.publications.length;
    s.cancel(1);
    s.cancel(1);
    s.advance(3000, 999, 888);
    await Promise.all([s.task.close(), s.task.close()]);
    assert.equal(s.cancelled, 1);
    assert.equal(s.stops.length, 0);
    assert.equal(s.publications.length, count);
    assert.equal(s.starts.length, 1);
    s.check();
  }
  console.log('PASS system live view, original ID, counters, throttling and cancellation');
  for (const managed of [false, true]) {
    const s = simulation();
    if (managed) s.progress = [];
    assert.equal(await s.start(), true);
    s.advance(0, 0, 0);
    const sample = async (code = 0, ms = 3000) => {
      if (managed) s.progressError = code;
      else if (code) s.errors.push(code);
      s.advance(ms, s.now + ms, s.now + ms);
      await flush();
    };
    // A service outage must not stop a working task, switch update API,
    // or create a notification. A good sample resets the backoff.
    const temporary = managed ? 9800004 : 1600003;
    await sample(temporary);
    assert.deepEqual(s.stops, []);
    assert.equal(s.cancelled, 0);
    await sample(managed ? 9800007 : 1600009);
    await sample();
    assert.equal(s.cancelled, 0);
    if (managed) {
      assert.equal(s.publications.length, 0);
      assert.deepEqual(s.progress.map(item => item.continuousTaskId), [1, 1]);
      assert.match(s.progress[1].progressInfo.title, /1000 B\/s/);
    } else {
      assert.deepEqual(s.publications.map(item => item.id), [901, 901, 901, 901]);
      assert.match(s.publications.at(-1).template.data.title, /1000 B\/s/);
    }
    const attempts = () => managed ? s.progressAttempts.length : s.publications.length;
    for (const ms of [3000, 3000, 3000, 6000, 12000, 24000, 30000, 30000]) {
      const count = attempts();
      await sample(0, ms - 1);
      assert.equal(attempts(), count);
      await sample(temporary, 1);
      assert.equal(attempts(), count + 1);
      assert.equal(s.cancelled, 0);
    }
    assert.deepEqual(s.stops, []);
    const count = attempts();
    s.task.style = { speed:true, names:'Fresh' };
    await sample(0, 30000);
    const recovered = managed ? s.progress.at(-1).progressInfo : s.publications.at(-1).template.data;
    assert.match(recovered.fileName, /Fresh/);
    assert.match(recovered.title, /1000 B\/s/);
    await sample();
    assert.equal(attempts(), count + 2, 'resume the 3-second cadence after recovery');
    assert.ok(s.progressAttempts.every(id => id === 1));
    assert.ok(s.publications.every(p => !managed && p.id === 901));
    assert.equal(s.starts.length, 1);
    await s.task.close();
    s.check();
  }
  for (const code of [0, 201, 9800005, 9800006, 1600007, 1600004, 1600005, 1600014, 1600020]) {
    const s = simulation();
    const managed = [0, 201, 9800005, 9800006].includes(code);
    if (managed) s.progress = [];
    assert.ok(await s.start());
    s.advance(0, 0, 0);
    for (let attempt = 1; attempt <= 3; attempt++) {
      if (managed) s.progressError = 9800004;
      else s.errors.push(1600003);
      s.advance(3000, attempt, attempt);
      await flush();
    }
    if (!code) s.cancel(1);
    else if (managed) s.progressError = code;
    else s.errors.push(code);
    s.advance(6000, 4, 4);
    await flush();
    assert.equal(s.cancelled, 1);
    s.progressError = 0;
    s.advance(60000, 5, 5);
    await flush();
    assert.equal(s.progressAttempts.length + s.publications.length, code ? 5 : 4);
    assert.equal(s.starts.length, 1);
    assert.deepEqual(s.stops, code ? [1] : []);
    s.check();
  }
  for (const reason of ['dismiss', 'missing', 'disabled']) {
    const s = simulation();
    assert.ok(await s.start());
    s.errors.push(1600003);
    s.advance(3000, 1, 1);
    await flush();
    assert.equal(s.cancelled, 0);
    if (reason === 'dismiss') s.cancel(1);
    else s.errors.push(reason === 'missing' ? 1600007 : 1600004);
    s.advance(3000, 2, 2);
    await flush();
    s.advance(3000, 3, 3);
    await flush();
    assert.equal(s.cancelled, 1);
    assert.deepEqual(s.stops, reason === 'dismiss' ? [] : [1]);
    assert.equal(s.publications.length, reason === 'dismiss' ? 2 : 3);
    assert.equal(s.starts.length, 1);
    s.check();
  }
  console.log('PASS capped transfer backoff, latest sample, recovery, cancellation and permission revocation');
  for (const flag of ['agentError', 'subscribeError', 'startError', 'updateError', 'missing']) {
    const s = simulation();
    s[flag] = true;
    if (flag === 'updateError') s.errors.push(1600004);
    if (flag === 'missing') s.errors.push(1600007);
    assert.equal(await s.start(), false);
    await s.task.close();
    assert.equal(s.cancelled, flag === 'missing' || flag === 'updateError' ? 1 : 0);
    assert.equal(s.stops.length, s.publications.length);
    s.check();
  }
  for (const code of [201, 1600005, 1600020]) {
    const s = simulation();
    if (code === 201) {
      s.progress = [];
      s.progressError = code;
    } else {
      s.errors.push(code);
    }
    assert.equal(await s.start(), false);
    await s.task.close();
    assert.equal(s.cancelled, 1, 'do not fall back to a new notification after an explicit denial');
    assert.equal(s.publications.length, code === 201 ? 0 : 1);
    s.check();
  }
  {
    const s = simulation();
    s.errors.push(401);
    assert.equal(await s.start(), true);
    assert.deepEqual(s.publications.map(r => r.id), [901, 901]);
    assert.ok(!s.publications[1].actionButtons);
    s.errors.push(1600007);
    s.advance(3000, 12, 34);
    await flush();
    s.advance(3000, 56, 78);
    assert.equal(s.cancelled, 1);
    assert.equal(s.publications.length, 3);
    assert.equal(s.starts.length, 1);
    s.check();
  }
  {
    const s = simulation();
    s.noTaskId = true;
    s.stopError = true;
    assert.equal(await s.start(false), true);
    assert.ok(!s.publications[0].actionButtons);
    await s.task.close();
    // The failed single-task overload is followed by a targeted retry
    // using the task ID the OS reports for this exact notification.
    assert.deepEqual(s.stops, [undefined, 1]);
    s.check();
  }
  console.log('PASS startup rollback, action compatibility, missing notices and optional task ID');
  {
    const s = simulation();
    s.startGate = gate();
    const opening = s.start();
    await flush();
    s.cancel(1);
    s.startGate.release();
    assert.equal(await opening, false);
    await s.task.close();
    assert.equal(s.cancelled, 1);
    assert.equal(s.publications.length, 0);
    assert.equal(s.stops.length, 0);
    s.check();
  }
  {
    const s = simulation();
    s.progress = [];
    s.startGate = gate();
    const first = s.start();
    await flush();
    const stale = [...s.watchers][0];
    const closing = s.task.close();
    const second = s.start();
    s.startGate.release();
    assert.equal(await first, false);
    await closing;
    assert.equal(await second, true);
    stale({id:1});
    assert.equal(s.cancelled, 0);
    assert.deepEqual(s.stops, [1]);
    assert.equal(s.starts.length, 2);
    assert.ok(s.starts.every(x => x.request.progressInfo && x.request.wantAgent.kind === 'home'));
    assert.equal(s.publications.length, 0);
    await s.task.close();
    assert.deepEqual(s.stops, [1,2]);
    s.check();
  }
  for (const sameTask of [false, true]) {
    const s = simulation();
    s.progress = [];
    assert.ok(await s.start());
    s.stopError = true;
    s.list = [{notificationId:901, continuousTaskId:sameTask ? 1 : 7, backgroundModes:['dataTransfer']}];
    await s.task.close();
    assert.deepEqual(s.stops, sameTask ? [1,1] : [1]);
    s.stopError = false;
    assert.ok(await s.start());
    await s.task.close();
    assert.deepEqual(s.stops, sameTask ? [1,1,1,2] : [1,2]);
    s.check();
  }
  console.log('PASS progress in first request, rapid reconnect, stale task cancellation and targeted retry');
  for (const phase of ['startGate', 'updateGate']) {
    const s = simulation();
    s[phase] = gate();
    const first = s.start();
    await flush();
    const stale = [...s.watchers][0];
    const close = s.task.close();
    const next = s.start();
    await flush();
    assert.equal(s.starts.length, 1);
    s[phase].release();
    assert.equal(await first, false);
    await close;
    assert.equal(await next, true);
    stale({ id: 1, reason: 1 });
    assert.equal(s.cancelled, 0);
    assert.equal(s.publications.at(-1).id, 902);
    await s.task.close();
    assert.deepEqual(s.stops, [1, 2]);
    s.check();
  }
  {
    const s = simulation();
    await s.start();
    s.updateGate = gate();
    s.advance(3000, 1, 1);
    s.advance(3000, 2, 2);
    assert.equal(s.publications.length, 2);
    const closed = s.task.close();
    await flush();
    assert.equal(s.stops.length, 0);
    s.updateGate.release();
    await closed;
    assert.deepEqual(s.stops, [1]);
    s.check();
  }
  console.log('PASS cancellation before callback, close during start or update, rapid reconnect and stale events');
})().catch(error => { console.error(error); process.exitCode = 1; });
