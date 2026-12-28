// Run after tools/harmonyos-windows/scripts/Use-DevEco.ps1. No live network is used.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const source = fs.readFileSync(path.resolve(__dirname, '../entry/src/main/ets/vpn/NetworkWatch.ets'), 'utf8');
const script = ts.transpileModule(source, {
  compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
}).outputText;

function simulator(id = 101) {
  const events = {}, timers = new Map(), outcomes = [], changes = [], logs = [];
  let clock = 0, next = 0, current = id;
  const schedule = (fn, ms) => {
    timers.set(++next, { due: clock + ms, fn });
    return next;
  };
  const flush = () => new Promise(resolve => setImmediate(resolve));
  const connection = {
    NetBearType: { BEARER_WIFI: 1, BEARER_CELLULAR: 0, BEARER_ETHERNET: 3 },
    createNetConnection: () => ({
      on(type, fn) { events[type] = fn; },
      register(cb) { cb(); },
      unregister(cb) { cb(); }
    }),
    getDefaultNet: async () => outcomes.length ? outcomes.shift()() : { netId: current },
    getNetCapabilities: async net => ({ bearerTypes: [net.netId === 102 ? 0 : 1] })
  };
  const kit = { connection, hilog: { info: (...args) => logs.push(args), warn() {} } };
  const mod = {};
  new Function('exports', 'require', 'setTimeout', 'clearTimeout', script)(
    mod, () => kit, schedule, key => timers.delete(key));
  const watch = new mod.NetworkWatch(online => changes.push(online));
  return {
    watch, changes, outcomes, logs, events,
    move(netId) {
      const old = current;
      current = netId;
      if (old) events.netLost({ netId: old });
      if (netId) events.netAvailable({ netId });
      else events.netUnavailable();
    },
    async advance(ms) {
      const until = clock + ms;
      await flush();
      for (;;) {
        const entry = [...timers].sort((a, b) => a[1].due - b[1].due)[0];
        if (!entry || entry[1].due > until) break;
        timers.delete(entry[0]);
        clock = entry[1].due;
        entry[1].fn();
        await flush();
      }
      clock = until;
    }
  };
}

async function run() {
  const app = simulator();
  app.watch.start();
  await app.advance(2000);
  app.move(101); // netLost + netAvailable for the same current Wi-Fi.
  await app.advance(2000);
  app.events.netLost({ netId: 101 }); // late loss with no subsequent availability callback.
  await app.advance(2000);
  app.events.netLost({ netId: 102 });
  app.events.netAvailable({ netId: 101 });
  await app.advance(2000);
  assert.deepEqual(app.changes, [], 'duplicate, stale and coalesced notifications are not a handoff');

  app.move(102);
  await app.advance(610);
  app.move(101);
  await app.advance(2000);
  app.move(0);
  await app.advance(610);
  app.move(101);
  await app.advance(2000);
  assert.deepEqual(app.changes, [], 'an unconfirmed detour or transient empty network must not reset the core');

  app.move(102);
  await app.advance(1000);
  app.events.netLost({ netId: 101 });
  app.events.netAvailable({ netId: 102 });
  await app.advance(2000);
  app.move(101);
  await app.advance(1000);
  assert.deepEqual(app.changes, [true, true], 'each real change gets one refresh');
  assert.deepEqual(app.logs.map(args => args.at(-1)), ['cellular', 'wifi']);

  app.move(0);
  await app.advance(1000);
  app.events.netUnavailable();
  await app.advance(2000);
  app.move(101);
  await app.advance(1000);
  assert.deepEqual(app.changes, [true, true, false, true], 'confirmed outage then same Wi-Fi recovery');

  const errors = simulator();
  errors.watch.start();
  await errors.advance(2000);
  errors.outcomes.push(() => { throw Error('service unavailable'); });
  errors.move(102);
  await errors.advance(3000);
  assert.deepEqual(errors.changes, [true], 'retry a failed read without synthesizing a loss');
  errors.outcomes.push(() => ({ netId: 0 }));
  errors.events.netLost({ netId: 102 });
  await errors.advance(3000);
  assert.deepEqual(errors.changes, [true], 'one stale lookup cannot force an outage');
  errors.outcomes.push(() => ({ netId: 102 }));
  errors.move(0);
  await errors.advance(3000);
  assert.deepEqual(errors.changes, [true, false], 'default can lag behind the loss callback');

  const race = simulator();
  let baseline;
  race.outcomes.push(() => new Promise(done => { baseline = done; }));
  race.watch.start();
  await race.advance(2000);
  baseline({ netId: 102 });
  await race.advance(2000);
  race.move(101);
  await race.advance(2000);
  assert.deepEqual(race.changes, [], 'registration can complete before the initial sample');

  const late = simulator();
  late.watch.start();
  await late.advance(2000);
  let resolve;
  late.outcomes.push(() => new Promise(done => { resolve = done; }));
  late.move(102);
  await late.advance(1000);
  late.move(101);
  await late.advance(2000);
  resolve({ netId: 102 });
  await late.advance(2000);
  assert.deepEqual(late.changes, [], 'a stale response cannot replace the current default');
  late.move(102);
  await late.advance(400);
  late.watch.stop();
  late.events.netAvailable({ netId: 102 });
  await late.advance(2000);
  assert.deepEqual(late.changes, [], 'stopped observers ignore pending callbacks');

  const offline = simulator(0);
  offline.watch.start();
  await offline.advance(2000);
  offline.move(101);
  await offline.advance(1000);
  assert.deepEqual(offline.changes, [true], 'start offline and recover');
  console.log('NetworkWatch handoff, coalescing, retry and recovery checks passed');
}

run().catch(err => { console.error(err); process.exitCode = 1; });
