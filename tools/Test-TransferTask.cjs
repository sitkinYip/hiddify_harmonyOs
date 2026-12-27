// Use-DevEco.ps1, then node tools/Test-TransferTask.cjs. All services and clocks are local fakes.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/notifications/TransferTask.ets'), 'utf8');
const js = ts.transpileModule(source, { compilerOptions: {
  target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS
} }).outputText;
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
    watchers: new Set(), logs: [], cancelled: 0, errors: [] };
  const failure = code => { throw Object.assign(new Error('PRIVATE'), { code }); };
  const tasks = {
    async getAllContinuousTasks() {
      return [{notificationId:901, continuousTaskId:1, backgroundModes:['dataTransfer']}];
    },
    updateDataTransferProgress(ctx, progress) {
      if (s.progressError) failure(s.progressError);
      assert.equal(ctx, context);
      s.progress.push(progress);
    },
    on(event, fn) { if (s.subscribeError) failure(401); s.watchers.add(fn); },
    off(event, fn) { s.watchers.delete(fn); },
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
  s.start = (withButton = true) => s.task.start(context, withButton ? stopAgent : undefined, () => { s.cancelled++; });
  s.cancel = id => [...s.watchers].forEach(listener => listener({ id, reason: 1, detailedReason: 3 }));
  s.advance = (ms, up, down) => { s.now += ms; s.task.sample(up, down); };
  s.check = () => {
    assert.equal(s.watchers.size, 0);
    assert.equal(s.actions.length, s.cancelledAgents.length);
    assert.ok(s.cancelledAgents.every(agent => agent.kind === 'home'));
    assert.doesNotMatch(JSON.stringify(s.logs), /PRIVATE|test\.local/);
    assert.ok(s.logs.every(line => line[1] === 'Hiddify'));
    for (const request of s.publications) {
      assert.ok(request.updateOnly);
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
    s.progress = [];
    assert.equal(await s.start(), true);
    assert.equal(s.progress[0].continuousTaskId, 1);
    assert.equal(s.progress[0].wantAgent.kind, 'stop');
    assert.match(s.progress[0].progressInfo.fileName, /^点按断开/);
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
    console.log('PASS API 26.0.1 managed transfer updates with one task, explicit stop and held protection');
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
    assert.equal(s.progress.length, 241);
    assert.ok(s.progress.every(p => p.continuousTaskId === 1 && !('progressValue' in p.progressInfo)));
    s.progressError = 9800005;
    s.advance(3000, 2, 4);
    await flush();
    assert.equal(s.cancelled, 1);
    assert.equal(s.publications.length, 0);
    s.check();
    const stalled = simulation();
    stalled.errors.push(1600004);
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
  for (const flag of ['agentError', 'subscribeError', 'startError', 'updateError', 'missing']) {
    const s = simulation();
    s[flag] = true;
    if (flag === 'updateError') s.errors.push(1600004);
    if (flag === 'missing') s.errors.push(1600007);
    assert.equal(await s.start(), false);
    await s.task.close();
    assert.equal(s.cancelled, flag === 'missing' ? 1 : 0);
    assert.equal(s.stops.length, s.publications.length);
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
