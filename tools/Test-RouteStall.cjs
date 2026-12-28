// Local counters only. No socket, subscription, or device is needed.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const source = fs.readFileSync(path.resolve(__dirname, '../entry/src/main/ets/vpn/RouteStall.ets'), 'utf8');
const script = ts.transpileModule(source, {
  compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
}).outputText;
const mod = {};
new Function('exports', script)(mod);

function session() {
  const guard = new mod.RouteStall();
  assert.equal(guard.sample(0, 2, 5, 6), false, 'old counters only seed the baseline');
  return guard;
}

for (const [first, second] of [[6, 6], [6, 1], [1, 6]]) {
  const guard = session();
  assert.equal(guard.sample(1800, 2, 17, first), false, 'one burst is a single observation');
  assert.equal(guard.sample(3600, 2, 17, second), false, 'a changed DNS error cannot count as a dial');
  assert.equal(guard.sample(5400, 2, 18, second), true);
  assert.equal(guard.sample(7200, 2, 18, second), false);
}

for (const code of [0, 1, 2, 3, 4, 5, 7, 99]) {
  const guard = session();
  for (let i = 1; i <= 40; ++i) {
    assert.equal(guard.sample(1800 * i, 2, 5 + i, code), false, 'no route failure in this sequence');
  }
}

{
  const guard = session();
  for (let i = 1; i <= 36; ++i) {
    assert.equal(guard.sample(i * 1800, 2, 6, 6), false, 'idle or one stalled stream is not an outage');
  }
  assert.equal(guard.sample(66600, 2, 7, 6), false, 'the previous evidence expired');
  assert.equal(guard.sample(68400, 3, 8, 6), false, 'a reply wins over a concurrent failure');
  assert.equal(guard.sample(70200, 3, 9, 6), false);
  assert.equal(guard.sample(72000, 3, 10, 4), false, 'unrelated errors do not count');
  assert.equal(guard.sample(73800, 3, 11, 6), true);
}

for (const [time, answer, failure] of [[3600, 2, 0], [3600, 0, 7], [500, 2, 7], [60000, 2, 12]]) {
  const guard = session();
  assert.equal(guard.sample(1800, 2, 6, 6), false);
  assert.equal(guard.sample(time, answer, failure, 6), false, 'counter reset, clock rollback or sleep');
  assert.equal(guard.sample(time + 1800, answer, failure + 1, 6), false);
  assert.equal(guard.sample(time + 3600, answer, failure + 2, 6), true);
}
{
  const guard = session();
  assert.equal(guard.sample(1800, 2, 6, 6), false);
  assert.equal(guard.sample(3600, 2, NaN, 6), false);
  assert.equal(guard.sample(5400, 2, 8, 6), false);
  assert.equal(guard.sample(7200, 2, 9, 6), false);
  assert.equal(guard.sample(9000, 2, 10, 6), true);
  guard.reset();
  assert.equal(guard.sample(10800, 2, 11, 6), false);
  assert.equal(guard.sample(12600, 2, 12, 6), false);
  assert.equal(guard.sample(14400, 2, 13, 6), true, 'a new session has its own budget');
}

{
  const guard = session();
  assert.equal(guard.sample(1800, 2, 6, 6), false);
  assert.equal(guard.sample(7800, 2, 6, 6), false);
  assert.equal(guard.sample(13800, 2, 7, 1), true, 'hint valid up to 12 seconds');
  for (let i = 1; i <= 16; ++i) {
    assert.equal(guard.sample(13800 + i * 1800, 2, 7 + i, 6), false, 'cooldown');
  }
  assert.equal(guard.sample(43800, 2, 24, 6), false, 'require two new failures after cooldown');
  assert.equal(guard.sample(45600, 2, 25, 6), true);
}

// Simulated intermittent route loss with unchanged cumulative answer count.
// These are requests for verification, never decisions to switch a node.
{
  const guard = session();
  const events = [[1, 4], [11, 6], [18, 6], [21, 6], [27, 6], [30, 1], [32, 6], [36, 6], [42, 6],
    [44, 6], [46, 1], [56, 1], [59, 6], [63, 6], [66, 6], [70, 6], [82, 1], [88, 6], [98, 1]];
  const checks = [];
  let n = 0, last = 0;
  for (let now = 1800; now <= 150000; now += 1800) {
    while (n < events.length && events[n][0] * 1000 <= now) last = events[n++][1];
    if (guard.sample(now, now < 100000 ? 2 : 3, 5 + n, last)) checks.push(now);
  }
  assert.deepEqual(checks, [18000, 59400]);
  console.log('PASS route failure replay, recheck requests at ms:', checks);
}
console.log('PASS no idle traffic, burst deduplication, mixed timeouts, cooldown, resets and sleep');
