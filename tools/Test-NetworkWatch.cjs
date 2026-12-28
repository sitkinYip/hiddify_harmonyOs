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
  const events = {}, timers = new Map(), outcomes = [], changes = [], reasons = [], logs = [];
  const ip = address => ({ address });
  const subnet = (address, prefixLength) => ({ address: ip(address), prefixLength });
  const props = {
    interfaceName: 'wlan0', mtu: 1500, isIPv4LinkValid: true, isIPv6LinkValid: true,
    linkAddresses: [subnet('192.0.2.3', 24), subnet('2001:db8::1', 64)],
    dnses: [ip('192.0.2.53'), ip('2001:db8::53')],
    routes: [
      { interface: 'wlan0', destination: subnet('0.0.0.0', 0), gateway: ip('192.0.2.1'),
        isDefaultRoute: true, hasGateway: true },
      { interface: 'wlan0', destination: subnet('192.0.2.0', 24), isDefaultRoute: false, hasGateway: false }
    ]
  };
  const caps = { networkCap: [12, 16], linkDownBandwidthKbps: 50000 };
  let clock = 0, next = 0, current = id;
  const capabilities = netId => ({ bearerTypes: [netId === 102 ? 0 : 1], ...caps });
  const schedule = (fn, ms) => {
    timers.set(++next, { due: clock + ms, fn });
    return next;
  };
  const flush = () => new Promise(resolve => setImmediate(resolve));
  const connection = {
    NetBearType: { BEARER_WIFI: 1, BEARER_CELLULAR: 0, BEARER_ETHERNET: 3 },
    NetCap: { NET_CAPABILITY_VALIDATED: 16, NET_CAPABILITY_CHECKING_CONNECTIVITY: 31 },
    createNetConnection: () => ({
      on(type, fn) { events[type] = fn; },
      register(cb) { cb(); },
      unregister(cb) { cb(); }
    }),
    getDefaultNet: async () => outcomes.length ? outcomes.shift()() : { netId: current },
    getNetCapabilities: async net => capabilities(net.netId),
    getConnectionProperties: async () => props
  };
  const kit = { connection, hilog: { info: (...args) => logs.push(args), warn() {} } };
  const mod = {};
  new Function('exports', 'require', 'setTimeout', 'clearTimeout', script)(
    mod, () => kit, schedule, key => timers.delete(key));
  const watch = new mod.NetworkWatch((online, reason) => {
    changes.push(online);
    reasons.push(reason);
  });
  return {
    watch, changes, reasons, outcomes, logs, events, props, caps, connection, timers,
    reportLink(netId = current, value = props) {
      events.netConnectionPropertiesChange({ netHandle: { netId }, connectionProperties: value });
    },
    reportCaps(netId = current, value = capabilities(netId)) {
      events.netCapabilitiesChange({ netHandle: { netId }, netCap: value });
    },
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
  assert.deepEqual(app.changes, [], 'an unconfirmed detour must not reset the core');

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
  assert.deepEqual(app.reasons, [1, 1, 1, 1]);

  const blink = simulator();
  blink.watch.start();
  await blink.advance(2000);
  blink.move(0);
  await blink.advance(610);
  blink.move(101);
  blink.events.netAvailable({ netId: 101 });
  await blink.advance(1000);
  assert.deepEqual(blink.changes, [true], 'same Wi-Fi recovery must not announce an unconfirmed outage');
  blink.events.netLost({ netId: 101 });
  await blink.advance(165);
  blink.events.netAvailable({ netId: 101 });
  await blink.advance(1000);
  assert.deepEqual(blink.reasons, [2, 2], 'short association loss is visible even if every lookup returns Wi-Fi');
  blink.events.netLost({ netId: 101 });
  await blink.advance(10000);
  assert.equal(blink.timers.size, 0, 'a stale loss must not start a permanent poller');
  blink.events.netAvailable({ netId: 101 });
  await blink.advance(10000);
  assert.deepEqual(blink.reasons, [2, 2], 'do not pair an expired loss with a later callback');

  const link = simulator();
  link.watch.start();
  link.events.netAvailable({ netId: 101 });
  link.reportCaps();
  link.reportLink();
  await link.advance(10000);
  link.props.linkAddresses.reverse();
  link.props.routes.reverse();
  link.props.dnses.reverse();
  link.reportLink();
  link.caps.linkDownBandwidthKbps = 10000;
  link.caps.networkCap = [16, 12, 99];
  link.reportCaps();
  link.reportCaps(102, { bearerTypes: [0], networkCap: [] });
  link.reportLink(102, { ...link.props, mtu: 1200 });
  assert.equal(link.timers.size, 0, 'order changes, unrelated networks and link speed do not schedule checks');
  link.caps.networkCap = [12, 31];
  link.reportCaps();
  await link.advance(1000);
  assert.deepEqual(link.changes, [], 'registration and validation in progress must not trigger handoffs');
  link.caps.networkCap = [12, 16];
  link.props.routes[1].gateway.address = '192.0.2.2';
  link.reportLink();
  await link.advance(310);
  link.props.dnses[1].address = '192.0.2.54';
  link.props.linkAddresses[1].address.address = '192.0.2.4';
  link.reportLink();
  await link.advance(1500);
  assert.deepEqual(link.reasons, [3], 'same-ID DHCP and route changes settle to one event');
  link.reportLink(101, { ...link.props, mtu: 1480 });
  link.reportCaps(101, { bearerTypes: [0], networkCap: [] });
  await link.advance(10000);
  assert.deepEqual(link.reasons, [3], 'late hints cannot replace current system properties');
  link.props.routes[1].gateway.address = '192.0.2.1';
  link.reportLink();
  await link.advance(1000);
  assert.deepEqual(link.reasons, [3, 3], 'gateway-only update');
  link.caps.networkCap = [12];
  link.reportCaps();
  await link.advance(1000);
  link.caps.networkCap = [12, 16];
  link.reportCaps();
  await link.advance(1000);
  link.caps.bearerTypes = [0];
  link.reportCaps();
  await link.advance(1000);
  assert.deepEqual(link.reasons, [3, 3, 4, 4, 4], 'confirmed validation and bearer transitions');
  assert.ok(link.changes.every(Boolean), 'unvalidated does not mean offline');
  assert.doesNotMatch(JSON.stringify(link.logs), /192\.0|2001:|wlan|101/);
  link.watch.stop();
  link.reportLink();
  link.reportCaps();
  assert.equal(link.timers.size, 0);

  const partial = simulator();
  partial.watch.start();
  await partial.advance(1000);
  const getProps = partial.connection.getConnectionProperties;
  partial.connection.getConnectionProperties = async () => { throw Error('try later'); };
  partial.caps.networkCap = [12];
  partial.reportCaps();
  await partial.advance(1000);
  partial.connection.getConnectionProperties = getProps;
  partial.props.linkAddresses[0].address.address = '192.0.2.9';
  partial.reportLink();
  await partial.advance(1000);
  assert.deepEqual(partial.reasons, [4, 3], 'failed property lookup must not erase the address baseline');
  partial.caps.networkCap = [12, 16];
  partial.reportCaps();
  await partial.advance(320);
  partial.caps.networkCap = [12];
  partial.reportCaps();
  await partial.advance(10000);
  assert.deepEqual(partial.reasons, [4, 3], 'transient validation change is not confirmed');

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
  errors.outcomes.push(...Array(3).fill(() => ({ netId: 0 })));
  errors.move(101);
  await errors.advance(5000);
  assert.deepEqual(errors.changes, [true, false, true], 'late default route after multiple stale reads');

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
