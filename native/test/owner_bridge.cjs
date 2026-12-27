'use strict';
const assert = require('node:assert/strict');
const bridge = require(process.argv[2]);
const block = ms => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);

async function run() {
  assert.deepEqual(await bridge.query(1), ['']);
  assert.equal(bridge.register(null), false);
  assert.equal(bridge.register((protocol, local, port, remote, destination) => {
    assert.deepEqual([protocol, local, remote, destination], [6, '172.19.0.1', '192.0.2.5', 443]);
    return 'org.example.p' + port;
  }), true);
  assert.deepEqual(await bridge.query(8), Array.from({ length: 8 }, (_, i) => 'org.example.p' + (50000 + i)));

  for (const bad of [() => 5, () => 'x'.repeat(129), () => 'x'.repeat(128) + '界',
    () => { throw Error('unavailable'); }]) {
    assert.equal(bridge.register(bad), true);
    assert.deepEqual(await bridge.query(1), ['']);
  }
  let calls = 0;
  assert.equal(bridge.register(() => {
    calls++;
    block(160);
    return 'org.example.expired';
  }), true);
  assert.deepEqual(await bridge.query(48), Array(48).fill(''));
  assert.equal(calls, 1);
  assert.equal(bridge.register(() => {
    bridge.unregister();
    return 'org.example.retired';
  }), true);
  assert.deepEqual(await bridge.query(8), Array(8).fill(''));
  assert.equal(bridge.register(() => 'org.example.active'), true);
  const stale = bridge.query(8);
  assert.equal(bridge.register(() => 'org.example.next'), true);
  assert.deepEqual(await stale, Array(8).fill(''));
  assert.deepEqual(await bridge.query(1), ['org.example.next']);
  bridge.unregister();
  bridge.unregister();
  assert.deepEqual(await bridge.query(1), ['']);
  assert.equal(bridge.register(() => ''), true); // Leave one registration for env cleanup.
  console.log('Owner bridge lifecycle passed');
}
run().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
