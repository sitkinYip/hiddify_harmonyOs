// Exercise the real LocalProxy + TunnelNotice lifecycle without device traffic.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));

const flush = () => new Promise(resolve => setImmediate(resolve));
function gate() {
  let release;
  const pending = new Promise(resolve => { release = resolve; });
  return { pending, release };
}

const config = { serviceMode: 'proxy', notify: true };
const events = new Map();
const channel = {
  listen: async (bundle, key, fn) => { events.set(key, fn); return key; },
  unlisten: key => { events.delete(key); }
};
const published = [];
let active, publishing, cancelling, starting;
let overlap = false;
const notifications = {
  SlotType: { SERVICE_INFORMATION: 1 },
  ContentType: { NOTIFICATION_CONTENT_BASIC_TEXT: 1 },
  getActiveNotifications: async () => active ? [active] : [],
  async publish(item) {
    if (publishing) await publishing.pending;
    if (active && !item.updateOnly) overlap = true;
    active = item;
    published.push(item);
  },
  async cancel() {
    if (cancelling) await cancelling.pending;
    active = undefined;
  }
};
const mocks = {
  '@kit.AbilityKit': { wantAgent: {
    OperationType: { START_ABILITY: 1, SEND_COMMON_EVENT: 4 },
    WantAgentFlags: { UPDATE_PRESENT_FLAG: 4, CONSTANT_FLAG: 5 },
    getWantAgent: async opt => opt.wants[0], cancel: async () => {}
  } },
  '@kit.ArkTS': { util: { generateRandomUUID: require('node:crypto').randomUUID } },
  '@kit.PerformanceAnalysisKit': { hilog: { info() {}, warn() {} } },
  '@kit.NotificationKit': { notificationManager: notifications },
  './VpnChannel': channel, '../vpn/VpnChannel': channel,
  './NetworkWatch': { NetworkWatch: class { start() {} stop() {} } },
  './NodeCommands': { SessionNodes: class { close() {} } },
  './TransferTask': { TransferTask: class { async close() {} }, noticeTitle: title => title },
  '../settings/SettingsStore': {
    effectiveSettings: s => s, loadSettings: async () => ({ ...config }), localProxyOpen: () => true
  },
  '../profiles/ProfileStore': { CHAIN_ERRORS: [], ProfileStore: class {
    async active() { return { content: 'sample', selected: 'A' }; }
    async nativeSettings() { return '{}'; }
    async measurementKey() { return 'route'; }
  } },
  'libhiddify.so': { default: {
    connectWithOptions: async () => { if (starting) await starting.pending; return 0; },
    stats: async () => '{"up":120,"down":190,"stopped":0}',
    command: async () => '{"code":0}', stop: async () => 0
  } }
};
function load(file) {
  const src = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets', file), 'utf8');
  const js = ts.transpileModule(src, { compilerOptions: {
    target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS
  } }).outputText;
  const exports = {};
  new Function('exports', 'require', 'setTimeout', 'clearTimeout', js)(
    exports, key => mocks[key], () => 1, () => {});
  return exports;
}
mocks['../notifications/TunnelNotice'] = load('notifications/TunnelNotice.ets');
const { LocalProxy } = load('vpn/LocalProxy.ets');
const ctx = { applicationInfo: { name: 'org.example' } };

async function main() {
  const proxy = new LocalProxy(ctx, 'first');
  assert.equal(await proxy.open(true), 'route');
  await flush();
  assert.equal(published.length, 0, 'foreground startup');
  proxy.visibility(false);
  proxy.visibility(true);
  await flush();
  assert.equal(published.length, 0, 'no stale background request');

  proxy.visibility(false);
  proxy.visibility(false);
  await flush();
  assert.equal(published.length, 1);
  assert.equal(active.content.normal.title, '本地代理');
  assert.equal(active.wantAgent.abilityName, 'EntryAbility');
  assert.equal(active.actionButtons[0].wantAgent.parameters.hdyNoticeStop, 'first');
  assert.equal(await proxy.open(false), 'route');
  await flush();
  assert.equal(published.length, 1, 'reload does not repost');
  cancelling = gate();
  proxy.visibility(true);
  await flush();
  proxy.visibility(false);
  proxy.visibility(true);
  proxy.visibility(false);
  await flush();
  assert.equal(published.length, 1, 'wait for previous cancellation');
  cancelling.release();
  await flush();
  assert.equal(published.length, 2, 'only the last visibility request applies');

  const removed = events.get(active.removalWantAgent.action);
  active = undefined;
  cancelling = gate();
  removed();
  proxy.visibility(true);
  proxy.visibility(false);
  cancelling.release();
  await flush();
  await proxy.open(false);
  await flush();
  assert.equal(published.length, 2, 'a manual dismissal survives reload and foreground changes');
  config.notify = false;
  await proxy.open(false);
  await flush();
  proxy.visibility(true);
  proxy.visibility(false);
  await flush();
  assert.equal(published.length, 2, 'disabled');
  config.notify = true;
  await proxy.open(false);
  await flush();
  assert.equal(published.length, 3, 'explicit opt-in resets dismissal');
  cancelling = gate();
  events.get(active.removalWantAgent.action)();
  active = undefined;
  config.notify = false;
  await proxy.open(false);
  config.notify = true;
  await proxy.open(false);
  await flush();
  assert.equal(published.length, 3, 'wait for delayed manual removal before re-enabling');
  cancelling.release();
  await flush();
  assert.equal(published.length, 4, 'rapid opt-out and opt-in still resets dismissal');
  proxy.visibility(true);
  await flush();
  assert.equal(active, undefined);

  publishing = gate();
  proxy.visibility(false);
  await flush();
  proxy.visibility(true);
  proxy.visibility(false);
  const stopped = proxy.close();
  publishing.release();
  assert.equal(await stopped, true);
  proxy.visibility(false);
  await flush();
  assert.equal(active, undefined, 'pending publish cleaned on stop');
  assert.equal(events.size, 0);

  starting = gate();
  const next = new LocalProxy(ctx, 'second');
  next.visibility(false);
  const opening = next.open(true);
  await flush();
  assert.equal(active, undefined, 'pending connection');
  starting.release();
  assert.equal(await opening, 'route');
  await flush();
  assert.equal(active.actionButtons[0].wantAgent.parameters.hdyNoticeStop, 'second');
  config.notify = false;
  await next.open(false);
  await flush();
  assert.equal(active, undefined, 'disable existing notification');
  assert.equal(await next.close(), true);
  assert.equal(overlap, false);
  assert.equal(events.size, 0);
  console.log('PASS local proxy notification visibility, delayed publication and cancellation, dismissal, reload, stop');
}
main().catch(err => { console.error(err); process.exitCode = 1; });
