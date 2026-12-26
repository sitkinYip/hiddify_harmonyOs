// Run after Use-DevEco.ps1. The native engine and extension use different
// channels. Deterministic timers let the tests replay late replies and backgrounding.
const assert = require('node:assert/strict');
const path = require('node:path');
const fs = require('node:fs');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const js = ts.transpileModule(fs.readFileSync(path.join(__dirname,
  '../entry/src/main/ets/profiles/NodeSession.ets'), 'utf8'), {
  compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
}).outputText;
const settings = {};
new Function('exports', 'require', ts.transpileModule(fs.readFileSync(path.join(__dirname,
  '../entry/src/main/ets/settings/SettingsStore.ets'), 'utf8'), {
  compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
}).outputText)(settings, () => ({}));
const empty = () => ({ delays: [], downloads: [], uploads: [] });
const profile = { id: 'one', nodes: ['first', 'second'], selected: 'first', updatedAt: 1 };
const sample = { delays: [180, 90], downloads: [0, 13000], uploads: [0, 17000] };
const response = data => JSON.stringify({ code: 0, selected: 0, active: 0, testing: false,
  delays: [0, 0], downloads: [0, 0], uploads: [0, 0], ...data });
function fixture() {
  let seq = 0;
  const timers = new Map();
  const log = { offline: [], live: [], replies: [], views: [], errors: [], writes: [], selections: [], timers };
  const services = {
    '../settings/SettingsStore': settings,
    './ProfileStore': { noMeasurements: empty, AUTO_NODE: '#hdy-auto#' },
    'libhiddify.so': { default: { async command(request) {
      log.offline.push(JSON.parse(request));
      return log.replies.shift();
    } } }
  };
  const store = log.store = {
    async measurementKey(config) { return config?.route ?? log.route ?? 'initial'; },
    async nativeSettings(profile, config) { return JSON.stringify(config); },
    async active() { log.loaded = true; return { ...profile, content: 'PRIVATE' }; },
    async measurements(id, updated, key) { return key === 'initial' ? sample : empty(); },
    async remember(p, values, key) { log.writes.push({ id: p.id, values, key }); },
    async select(id, name) { log.selections.push([id, name]); }
  };
  const vpn = { async nodeCommand(...args) { log.live.push(args); return log.replies.shift(); },
    activeRoute() { return log.activeRoute ?? 'initial'; }, recheck() { log.checked = true; } };
  const mod = {};
  new Function('exports', 'require', 'setTimeout', 'clearTimeout', js)(mod, k => services[k],
    (fn, delay) => { timers.set(++seq, {fn, delay}); return seq; }, id => timers.delete(id));
  log.session = new mod.NodeSession({ filesDir: 'APP' }, store, vpn, (view, choice) =>
    log.views.push({ ...view, choice }), error => log.errors.push(error));
  log.tick = async () => {
    assert.equal(timers.size, 1);
    const [id, timer] = timers.entries().next().value;
    timers.delete(id);
    return timer.fn();
  };
  return log;
}
async function check(name, run) {
  const app = fixture();
  await app.session.reset(profile);
  await run(app, app.session);
  console.log('PASS', name);
}
async function main() {
  await check('Keep Top uses only the live core, wake does not change selection or persist sleeping state', async (app, session) => {
    await assert.rejects(session.run('wake',1,{}), /断开/);
    assert.deepEqual(app.offline, []);
    session.connect(true);
    app.replies.push(response({selected:-1,active:0,sleeping:[1],excluded:[]}));
    await app.tick();
    assert.deepEqual(app.views.at(-1).sleeping,[1]);
    app.replies.push(response({selected:-1,active:0,sleeping:[],excluded:[]}));
    await session.run('wake',1,{});
    assert.deepEqual(app.live.at(-1),['wake',1]);
    assert.deepEqual(app.views.at(-1).sleeping,[]);
    app.replies.push(response({selected:-1,active:1,sleeping:[],excluded:[0]}));
    await session.run('wake',-1,{});
    assert.deepEqual(app.views.at(-1).excluded,[0]);
    assert.deepEqual(app.selections,[]);
    session.connect(false);
    assert.deepEqual(app.views.at(-1).excluded ?? [],[]);
  });
  await check('distributed traffic is not attributed to a single proxy', async (app, session) => {
    session.connect(true);
    app.replies.push(response({selected:-1,active:1,distributed:true,delays:[16,29]}));
    await app.tick();
    assert.equal(app.views.at(-1).active,-1);
    assert.equal(app.views.at(-1).distributed,true);
    assert.equal(app.views.at(-1).choice,'#hdy-auto#');
    assert.equal(app.views.at(-1).recent,-1);
    for (const recent of [0,1,2,4,0.5,-1]) {
      app.replies.push(response({selected:-1,active:-1,recent,distributed:true,delays:[16,29]}));
      await app.tick();
      assert.equal(app.views.at(-1).recent, recent === 0 || recent === 1 ? recent : -1);
      assert.equal(app.views.at(-1).active,-1);
      assert.equal([...app.timers.values()][0].delay,2500);
    }
    app.replies.push(response({selected:0,active:0,distributed:true}));
    await session.run('select',0,{});
    assert.equal(app.views.at(-1).active,0);
    assert.equal(app.views.at(-1).distributed,false);
    assert.equal(app.views.at(-1).recent,-1);
    session.connect(false);
    assert.equal(app.views.at(-1).recent ?? -1,-1);
  });
  const provider = { chainMode: 'warp_auto', chainConsent: 'warp', chainStatus: 'extra_security' };
  await check('third-party offline probes never load profiles or enter Go', async (app, session) => {
    for (const chainStatus of ['extra_security', 'unblocker']) {
      for (const op of ['test', 'speed']) {
        await assert.rejects(session.run(op, -1, {...provider, chainStatus}), /离线测速/);
        await assert.rejects(session.run(op, 0, {...provider, chainStatus, chainConsent: 'psiphon'}), /授权/);
      }
    }
    await assert.rejects(session.run('select', -1, provider), /手动选择/);
    await session.run('select', 1, {...provider, chainProfileId: profile.id, chainNode: 'second'});
    await session.run('select', -1, {...provider, chainStatus: 'unblocker'});
    assert.equal(app.loaded, undefined);
    assert.deepEqual(app.offline, []);
    assert.deepEqual(app.selections, [['one','second'],['one','#hdy-auto#']]);
  });
  await check('live route key and permissions survive changes to the draft', async (app, session) => {
    app.activeRoute = 'provider';
    session.connect(true);
    app.replies.push(response({delays:[75,0]}));
    await app.tick();
    assert.deepEqual(app.views.at(-1).values.delays, [75,0]);
    assert.equal(app.writes.at(-1).key, 'provider');
    for (const op of ['select', 'test', 'speed']) {
      app.replies.push(response({code:29}));
      await assert.rejects(session.run(op, 1, {chainStatus:'off'}), op === 'select' ? /断开 VPN/ : /重新连接测速/);
    }
    for (const [code, pattern] of [[21,/尚未就绪/],[26,/链式代理/],[28,/授权/]]) {
      app.replies.push(response({code}));
      await assert.rejects(session.run('test', 0, {}), pattern);
    }
    app.replies.push(response({selected:1, active:1}));
    await session.run('select', 1, provider);
    assert.equal(app.views.at(-1).choice, 'second');
    assert.equal(app.offline.length, 0);
  });
  await check('reattached live route ignores saved settings and unknown routes are not cached', async (app, session) => {
    app.activeRoute = 'provider';
    session.connect(true);
    await session.reset(profile);
    assert.deepEqual(app.views.at(-1).values, empty());
    app.activeRoute = '';
    await session.reset(profile);
    app.replies.push(response({delays:[75,0]}));
    await app.tick();
    assert.equal(app.writes.length, 0);
    session.connect(false);
    await new Promise(resolve => setImmediate(resolve));
    assert.deepEqual(app.views.at(-1).values, sample);
  });
  await check('offline route change drops previous values before a partial test', async (app, session) => {
    await session.settingsChanged({ route: 'new' });
    assert.deepEqual(app.views.at(-1).values, empty());
    app.replies.push(response({ delays: [43, 0] }));
    await session.run('test', 0, { route: 'new' });
    assert.deepEqual(app.views.at(-1).values.delays, [43, 0]);
    assert.equal(app.writes.at(-1).key, 'new');
    app.replies.push(response({ downloads: [0, 80] }));
    await session.run('speed', 1, { route: 'other' });
    assert.deepEqual(app.views.at(-1).values.delays, [0, 0]);
    assert.equal(app.writes.at(-1).key, 'other');
  });
  await check('settings saved while connected take effect on disconnect', async (app, session) => {
    session.connect(true);
    app.route = 'new';
    await session.settingsChanged({ route: 'new' });
    app.replies.push(response({ delays: [43, 0] }));
    await app.tick();
    assert.equal(app.writes.at(-1).key, 'initial');
    session.connect(false);
    await new Promise(resolve => setImmediate(resolve));
    assert.deepEqual(app.views.at(-1).values, empty());
  });
  await check('offline test, partial merge, sleep, cancel and selection', async (app, session) => {
    app.replies.push(response({ ...empty(), testing: true }),
      response({ testing: true, delays: [-2, 0] }), response({ delays: [60, 0] }), response({delays: [60, 0]}));
    await session.run('test', 0, {});
    assert.equal(app.offline[0].content, 'PRIVATE');
    await app.tick();
    assert.deepEqual(app.views.at(-1).values.delays, [-2, 90]);
    assert.equal(app.writes.length, 0);
    session.display(false, false);
    assert.equal(app.timers.size, 0);
    session.display(true, true);
    await app.tick();
    assert.deepEqual(app.writes.at(-1).values, { ...sample, delays: [60, 90] });
    assert.equal(app.timers.size, 0);
    await session.run('select', -1, {});
    assert.deepEqual(app.selections, [['one', '#hdy-auto#']]);
    assert.equal(app.live.length, 0);
    assert.ok(app.offline.slice(1).every(req => !req.content));
  });
  await check('status arriving after select cannot overwrite the active member', async (app, session) => {
    const stale = Promise.withResolvers();
    app.replies.push(stale.promise, response({selected: 1, active: 1, delays: [0, 70]}));
    session.connect(true);
    const behind = app.tick();
    await session.run('select', 1, {});
    stale.resolve(response({active: 0}));
    await behind;
    assert.equal(app.views.at(-1).active, 1);
    assert.equal(app.views.at(-1).choice, 'second');
    assert.equal(app.offline.length + app.selections.length, 0);
    assert.deepEqual(app.live, [['status', -1], ['select', 1]]);
    assert.equal(app.checked, true);
  });
  await check('online switch failure leaves live selection unchanged', async (app, session) => {
    app.replies.push(response({}), response({code: 21}));
    session.connect(true);
    await app.tick();
    await assert.rejects(session.run('select', 1, {}), /保留原节点/);
    assert.equal(app.views.at(-1).choice, 'first');
    assert.equal(app.checked, undefined);
    assert.equal(app.writes.length, 0);
  });
  await check('late cache never follows a profile change or overwrites a newer revision', async (app, session) => {
    const slow = Promise.withResolvers();
    app.store.measurements = async id => id === 'other' ? slow.promise : sample;
    const pending = session.reset({...profile, id:'other'});
    await new Promise(resolve => setImmediate(resolve));
    await session.reset(profile);
    slow.resolve(empty());
    await pending;
    assert.deepEqual(app.views.at(-1).values, sample);
    await session.run('select', 1, {});
    assert.deepEqual(app.selections, [['one', 'second']]);
  });
  await check('connecting while loading retains cached samples and holds polling', async (app, session) => {
    const slow = Promise.withResolvers();
    app.store.measurements = () => slow.promise;
    const pending = session.reset(profile);
    session.connect(true);
    assert.equal(app.timers.size, 0);
    slow.resolve(sample);
    await pending;
    app.replies.push(response({active:1, selected:-1}));
    await app.tick();
    assert.deepEqual(app.views.at(-1).values, sample);
    assert.equal(app.views.at(-1).choice, '#hdy-auto#');
  });
  await check('cancel before VPN startup releases the offline run', async (app, session) => {
    app.replies.push(response({testing:true}), response({}));
    await session.run('speed', 0, {});
    await session.cancelOffline();
    assert.equal(app.offline.at(-1).op, 'cancel');
    assert.equal(app.views.at(-1).testing, false);
    assert.equal(app.timers.size, 0);
  });
  await check('asynchronous errors are reported without raw native details', async (app, session) => {
    app.replies.push(response({testing:true}), response({code:15, reason:'PRIVATE'}));
    await session.run('test', 1, {});
    await app.tick();
    assert.equal(app.errors.length, 1);
    assert.doesNotMatch(app.errors[0], /PRIVATE/);
    assert.equal(app.timers.size, 0);
  });
}
main().catch(err => { console.error(err); process.exitCode = 1; });
