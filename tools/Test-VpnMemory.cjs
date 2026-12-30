// Run after tools/harmonyos-windows/scripts/Use-DevEco.ps1. All IO is simulated.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/vpn/VpnMemory.ets'), 'utf8');
const compiled = ts.transpileModule(source, {
  compilerOptions: {target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS}
}).outputText;
const settle = () => new Promise(resolve => setImmediate(resolve));
const records = new Map(), handles = new Map();
let next = 0, now = 1024 * 30000, listener, denied = false, diskFull = false, writes = 0;
let pending, release, waitStatus, resumeStatus, rejectEviction = false;
const evictions = [], commands = [], diagnostics = [];
const ctx = {
  on: (_, callback) => { listener = callback; return 0; },
  off: async () => { listener = undefined; }
};
const files = new Map([
  ['/proc/self/status', 'Name:\tPRIVATE\nVmRSS:\t 72000 kB\nRssAnon:\t 30000 kB\nRssFile:\t42000 kB\nVmSwap:\t45 kB\n'],
  ['/proc/self/oom_score_adj', '-250\n']
]);
const fileIo = {
  OpenMode: {READ_ONLY: 0, WRITE_ONLY: 1, CREATE: 2},
  async open(name, mode) {
    if (mode === 0 && denied) throw Error('sandbox');
    handles.set(++next, name);
    return { fd: next };
  },
  async read(fd, buffer) {
    if (waitStatus && handles.get(fd) === '/proc/self/status') await waitStatus;
    return Buffer.from(files.get(handles.get(fd))).copy(Buffer.from(buffer));
  },
  async close(file) { handles.delete(file.fd); },
  async write(fd, line, {offset}) {
    writes++;
    if (diskFull) throw Error('disk full');
    records.set(offset, { name: handles.get(fd), line });
    return line.length;
  }
};
const go = { live: 12, objects: 13, free: 1, mapped: 22, gc: 5, routines: 3, autoMember: 65432, other: 'PRIVATE' };
const mocks = {
  '@kit.AbilityKit': {
    AbilityConstant: { MemoryLevel: { MEMORY_LEVEL_LOW: 1, MEMORY_LEVEL_CRITICAL: 2 } },
    appMemoryOptimizer: { evictFilePages: async names => {
      evictions.push(names);
      if (rejectEviction) throw Error('PRIVATE');
    } }
  },
  '@kit.BasicServicesKit': { systemDateTime: { TimeType: {STARTUP: 0}, getUptime: () => now - 1 } },
  '@kit.ArkTS': { process: { pid: 123 }, util: { TextDecoder: { create: () => ({
    decodeToString: data => Buffer.from(data).toString('utf8')
  }) } } },
  '@kit.CoreFileKit': { fileIo },
  '@kit.PerformanceAnalysisKit': {
    hilog: { info: (...args) => diagnostics.push(args), warn: (...args) => diagnostics.push(args) },
    hidebug: {
      getAppNativeMemInfoAsync: async () => {
        if (denied) throw Error('unavailable');
        if (pending) await pending;
        return { pss: 62000n, rss: 73000n };
      },
      getAppVMObjectUsedSize: () => 512n,
      getNativeHeapAllocatedSize: () => 10240n,
      getSystemMemInfo: () => ({availableMem: 888n})
    }
  },
  'libhiddify.so': { default: { command: async request => {
    commands.push(JSON.parse(request));
    return JSON.stringify({code: 0, memory: {before: {...go, live: 16}, after: go}});
  } } }
};
function session() {
  const api = {};
  new Function('exports', 'require', 'Date', compiled)(api, id => mocks[id], {now: () => now});
  const instance = new api.VpnMemory();
  instance.start(ctx, '/private');
  return instance;
}
function read(offset) {
  const { name, line } = records.get(offset);
  assert.equal(name, '/private/hdy-vpn-memory-v1.bin');
  assert.equal(Buffer.byteLength(line), 256);
  assert.match(line, /^\[[\d,-]+\] *\n$/);
  return JSON.parse(line);
}
async function run() {
  let monitor = session();
  monitor.sample({up: 99, down: 123});
  await settle();
  assert.equal(writes, 0);
  monitor.sample(go);
  listener.onMemoryLevel(2);
  await settle();
  const metrics = [12,13,1,22,5,3,72000,30000,42000,45,62000,-250,512,10,888];
  assert.deepEqual(read(0), [now,123,0,now - 1,...metrics]);
  assert.deepEqual(read(256), [now,123,2,now - 1,...metrics,16,13,1,22,5,3]);
  monitor.stop();
  now += 1023 * 30000;
  mocks['@kit.ArkTS'].process.pid = 456;
  monitor = session();
  listener.onMemoryLevel(1);
  await settle();
  assert.equal(read(512 * 1024 - 256)[1], 456);
  assert.equal(read(0)[1], 123);
  denied = true;
  now += 30000;
  monitor.sample(go);
  await settle();
  assert.deepEqual(read(0), [now,456,0,now - 1,12,13,1,22,5,3,-1,-1,-1,-1,-1,-1001,512,10,888]);
  assert.equal(records.size, 3);
  denied = false;
  diskFull = true;
  monitor.sample(go);
  await settle();
  diskFull = false;
  pending = new Promise(resolve => { release = resolve; });
  monitor.sample(go);
  monitor.sample(go);
  await settle();
  monitor.stop();
  release();
  await settle();
  assert.equal(handles.size, 0);
  assert.equal(writes, 5);
  console.log('PASS private memory history, pressure, numeric allowlist, restart, wrap, denied, disk full and shutdown');
  const fresh = () => {
    monitor.stop();
    monitor = session();
    evictions.length = commands.length = diagnostics.length = 0;
  };
  const tick = (up=100, down=100, answered=1, failures=0) => {
    now += 2000;
    monitor.background(up, down, answered, failures);
  };
  const quiet = count => { for (let i = 0; i < count; i++) tick(); };
  fresh();
  quiet(10); // 18 seconds between the first and last samples.
  await settle();
  assert.equal(evictions.length, 0);
  tick();
  await settle();
  assert.deepEqual(evictions, [['libhdygo.so']]);
  assert.deepEqual(diagnostics.find(row => row[2].includes('Idle file')).slice(3), [42000,42000]);
  assert.equal(commands.length, 0);
  monitor.interruptIdle();
  quiet(200);
  await settle();
  assert.equal(evictions.length, 1, 'one request even across multiple returns to the background');
  assert.equal(writes, 5, 'no extra history or polling needed');
  console.log('PASS one background file-page request, no idle GC, no transport cleanup or extra writes');
  for (const interrupt of [
    () => monitor.interruptIdle(), () => { now += 25000; }, () => { now -= 2000; },
    () => tick(0,0), () => tick(100,32000), () => tick(100,100,2),
    () => tick(100,100,1,1), () => tick(NaN), () => tick(-1)
  ]) {
    fresh();
    quiet(10);
    interrupt();
    quiet(9);
    await settle();
    assert.equal(evictions.length, 0, 'foreground, network changes, suspension and counter errors reset idle');
    quiet(2);
    await settle();
    assert.equal(evictions.length, 1);
  }
  for (const increment of [100, 1024, 16384]) {
    fresh();
    for (let i = 0; i < 40; i++) tick(i * increment);
    await settle();
    assert.equal(evictions.length, 0, 'do not interrupt continuous transfers, including tiny packets');
  }
  fresh();
  quiet(10);
  tick(101);
  await settle();
  assert.equal(evictions.length, 0);
  tick(101);
  await settle();
  assert.equal(evictions.length, 1, 'a small keepalive is OK after traffic goes quiet');
  console.log('PASS foreground, reload, active transfers, counter restart, timer jumps and sparse keepalives');
  for (const interrupt of [
    () => monitor.stop(), () => monitor.interruptIdle(), () => tick(101),
    () => listener.onMemoryLevel(1), () => { now += 30000; }
  ]) {
    fresh();
    waitStatus = new Promise(resolve => { resumeStatus = resolve; });
    quiet(11);
    await settle();
    interrupt();
    resumeStatus();
    waitStatus = undefined;
    await settle();
    assert.equal(evictions.length, 0, 'stale asynchronous status read must not evict');
    assert.equal(handles.size, 0);
  }
  fresh();
  quiet(11);
  await settle();
  listener.onMemoryLevel(2);
  await settle();
  assert.equal(evictions.length, 1, 'idle and critical requests share the file cooldown');
  assert.deepEqual(commands, [{op:'memoryPressure',index:2}]);
  now += 120000;
  listener.onMemoryLevel(2);
  await settle();
  assert.equal(evictions.length, 2);
  fresh();
  quiet(11);
  listener.onMemoryLevel(2);
  await settle();
  quiet(100);
  await settle();
  assert.equal(evictions.length, 1, 'critical preempts idle');
  fresh();
  rejectEviction = true;
  quiet(11);
  await settle();
  quiet(100);
  await settle();
  assert.equal(evictions.length, 1, 'OS denial must not cause retry on every sample');
  assert.doesNotMatch(JSON.stringify(diagnostics), /PRIVATE/);
  assert.equal(handles.size, 0);
  assert.equal(commands.length, 0);
  monitor.stop();
  console.log('PASS stale read cancellation, critical pressure precedence, rejection and safe logging');
}
run().catch(error => { console.error(error); process.exitCode = 1; });
