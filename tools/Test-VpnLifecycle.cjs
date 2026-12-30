// From a repo-root PowerShell: & .\tools\harmonyos-windows\scripts\Use-DevEco.ps1
// Then run: node .\tools\Test-VpnLifecycle.cjs
// Exercise the actual ArkTS controller/extension with simulated system services.
// No network, device, user data or signing credentials are accessed.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
if (!process.env.DEVECO_SDK_HOME) throw Error('Run Use-DevEco.ps1 first.');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const vpn = path.resolve(__dirname, '../entry/src/main/ets/vpn');
const source = new Map();
const flush = () => new Promise(resolve => setImmediate(resolve));
const routeKey = Buffer.alloc(32, 29).toString('base64');

function simulation(options = {}) {
  const lifecycle = new Set();
  const memory = new Map();
  let memoryId = 0;
  const app = {
    applicationInfo: { name: 'test.local' }, filesDir: '/private',
    getApplicationContext: () => ({
      on: (type, listener) => {
        if (type !== 'environment') return lifecycle.add(listener);
        if (options.noMemoryObserver) throw Error('not available');
        const id = memoryId++;
        memory.set(id, listener);
        return id;
      },
      off: async (type, listener) => type === 'environment' ? memory.delete(listener) : lifecycle.delete(listener)
    })
  };
  const modules = new Map();
  const listeners = new Map();
  const timers = new Map();
  const states = [];
  const samples = [];
  const api = { states, samples, alive: true, probes: 0, sockets: 0, destroyed: 0, stopped: 0, holdProbe: options.holdFirst,
    starts: [], reloads: [], signals: [], key: routeKey, content: 'PRIVATE_CONTENT',
    selected: options.auto ? -1 : 0, saved: '', commands: [], resultParts: 0, uplink: 11,
    notifying: false, notices: 0, noticeOpens: 0, noticeClosed: 0, duplicateNotices: 0 };
  api.memory = memory;
  api.pressure = level => memory.forEach(listener => listener.onMemoryLevel(level));
  api.evictions = 0;
  const nodeCount = options.count ?? 3;
  const names = Array.from({ length: nodeCount }, (_, index) => 'PRIVATE_NODE' + index);
  const network = {};
  const connection = {
    NetBearType: { BEARER_WIFI: 1, BEARER_CELLULAR: 0, BEARER_ETHERNET: 3, BEARER_VPN: 4 },
    getAllNets: async () => {
      api.routeChecks = (api.routeChecks ?? 0) + 1;
      if (api.routeUnavailable) throw Error('unavailable');
      if (api.holdRoute) await new Promise(resolve => { api.continueRoute = resolve; });
      return api.otherVpn ? [{ netId: api.uplink }, { netId: 99 }] : [{ netId: api.uplink }];
    },
    createNetConnection: () => ({
      on(name, listener) { network[name] = listener; },
      register(cb) { cb(); },
      unregister(cb) { for (const key of Object.keys(network)) delete network[key]; cb(); }
    }),
    getDefaultNet: async () => ({ netId: api.uplink }),
    getNetCapabilities: async net => ({ bearerTypes: [net.netId === 99 ? 4 : api.uplink === 11 ? 1 : 0] })
  };
  api.network = id => {
    const old = api.uplink;
    api.uplink = id;
    if (old !== id) network.netLost?.({ netId: old });
    if (id) network.netAvailable?.({ netId: id });
  };
  api.background = () => lifecycle.forEach(listener => listener.onApplicationBackground());
  api.foreground = () => lifecycle.forEach(listener => listener.onApplicationForeground());
  let now = 0, seq = 0, extension, observer, onPeer, peerClosed;
  const schedule = (fn, ms, interval = false) => {
    timers.set(++seq, { fn, due: now + ms, interval: interval ? ms : 0 });
    return seq;
  };
  api.advance = async ms => {
    await flush();
    const end = now + ms;
    for (;;) {
      const event = [...timers.entries()].filter(([, item]) => item.due <= end)
        .sort((a, b) => a[1].due - b[1].due)[0];
      if (!event) break;
      const [id, item] = event;
      now = item.due;
      if (item.interval) item.due += item.interval;
      else timers.delete(id);
      item.fn();
      await flush();
    }
    now = end;
  };
  const rejectLeak = value => assert.doesNotMatch(JSON.stringify(value), /PRIVATE_|https?:\/\//);
  const parts = [];
  function deliver(event, data) {
    for (const [sub, receive] of listeners) {
      assert.equal(sub.publisherBundleName, data.bundleName);
      if (sub.events.includes(event)) receive(data);
    }
  }
  const events = {
    createSubscriberSync: info => info,
    subscribeToEvent: async (sub, fn) => listeners.set(sub, fn),
    unsubscribe: sub => listeners.delete(sub),
    publish(event, data, cb) {
      // Run assertions outside production catch blocks.
      queueMicrotask(() => {
        rejectLeak(data);
        assert.equal(data.bundleName, app.applicationInfo.name);
        const channel = load('./VpnChannel');
        if (event === channel.STATUS && ((options.freezeAtReady && data.code === channel.Signal.Ready) ||
          (api.freezeAtAuto && data.code === channel.Signal.AutoReady) ||
          (options.freezeAtGuard && data.code === channel.Signal.Guarding))) {
          options.freezeAtReady = api.freezeAtAuto = options.freezeAtGuard = false;
          api.dropStatus = true;
        }
        if (api.losePhase && channel.Signal[data.code] === api.losePhase) {
          api.losePhase = '';
          return;
        }
        if (event === channel.STATUS && data.code === channel.Signal.Network) {
          api.networkReports = (api.networkReports ?? 0) + 1;
        }
        if (event === channel.COMMAND) {
          api.signals.push(channel.Signal[data.code]);
          if (api.dropCommands) return;
          if (data.code === channel.Signal.ConfirmOwner) {
            assert.equal(data.data, api.challenge);
            assert.equal(data.parameters.detail, api.requested.session + ':' + api.requested.owner);
            if (options.staleOwner) data.data = crypto.randomUUID();
            if (options.rejectOwner) data.parameters.detail = api.requested.session + ':0';
          }
          if (data.code === channel.Signal.Activate && api.challenge) {
            assert.equal(data.data, api.requested.session);
            assert.equal(data.parameters.detail, api.challenge);
            if (options.staleActivation) data.parameters.detail = crypto.randomUUID();
            if (options.dropFirstActivation && !api.activationLost) {
              api.activationLost = true;
              return;
            }
          }
        } else if (event === channel.STATUS && api.dropStatus) {
          return;
        } else if (event === channel.STATUS && data.code === channel.Signal.RequestOwner) {
          assert.ok(data.data && data.data !== api.requested.session);
          api.challenge = data.data;
          if (options.backgroundFirst) {
            options.backgroundFirst = false;
            api.background();
          }
        }
        if (data.parameters.detail.includes('"offset"')) {
          const detail = JSON.parse(data.parameters.detail);
          assert.ok(data.parameters.detail.length < 16000);
          api.resultParts++;
          if (options.dropReply) return;
          if (options.reverse) {
            parts.push(data);
            if (parts.length === detail.count) {
              while (parts.length) deliver(event, parts.pop());
            }
            return;
          }
        }
        deliver(event, data);
      });
      cb(null);
    }
  };
  const system = {
    createVpnObserver: () => ({
      onAuthorizationResult: cb => { api.observers = (api.observers ?? 0) + 1; observer = cb; },
      offAuthorizationResult: () => { api.off = true; observer = undefined; }
    }),
    startVpnExtensionAbility: async want => {
      api.dispatches = (api.dispatches ?? 0) + 1;
      rejectLeak(want);
      api.noticeAtDispatch = !!api.notifying;
      if (options.deny) return observer(false);
      extension = new Ability();
      extension.context = app;
      api.requested = want.parameters;
      const delivered = options.want ? options.want(want) : want;
      extension.onCreate(delivered);
    },
    stopVpnExtensionAbility: async () => {
      api.extensionStops = (api.extensionStops ?? 0) + 1;
      if (options.holdRelease && api.sockets === 1) await new Promise(resolve => { api.finishRelease = resolve; });
      extension?.onDestroy();
      extension = undefined;
    },
    createVpnConnection: () => ({
      async protectProcessNet() { this.protectedNet = true; },
      async create(cfg) {
        if (options.createFailure) throw Object.assign(Error('PRIVATE_CREATE'), { code: 2203002 });
        assert.ok(this.protectedNet);
        assert.deepEqual(cfg.routes.map(r => [r.destination.address.address, r.destination.prefixLength, r.isDefaultRoute]),
          [['0.0.0.0', 0, true], ['::', 0, true]]);
        assert.deepEqual(cfg.dnsAddresses, ['172.19.0.2']);
        assert.equal(cfg.routes[1].gateway.address, '');
        assert.equal(cfg.routes[1].hasGateway, false);
        assert.equal(cfg.isIPv6Accepted, true);
        assert.equal(cfg.mtu, settings.mtu);
        api.config = cfg;
        api.sockets++;
        api.fd = 10 + api.sockets;
        return api.fd;
      },
      destroy: async () => {
        const stopped = api.stopped, started = api.starts.length;
        queueMicrotask(() => assert.equal(stopped, started, 'stop all Go instances before releasing the TUN'));
        api.destroyed++;
        api.fd = undefined;
      }
    })
  };
  const socket = {
    constructLocalSocketServerInstance: () => ({
      on: (_, fn) => { onPeer = fn; }, listen: async () => {}, close: async () => {}
    }),
    constructLocalSocketInstance: () => ({
      on: (_, fn) => { peerClosed = fn; },
      connect: async () => {
        if (options.noSocket) throw Error('unavailable');
        onPeer({ close: async () => peerClosed(), on(name, fn) { if (name === 'close') api.lostPeer = fn; } });
      },
      close: async () => {}
    })
  };
  const http = {
    AddressFamily: { ONLY_V4: 4, ONLY_V6: 6 },
    RequestMethod: { GET: 'GET' },
    HttpProtocol: { HTTP1_1: 0 },
    createHttp: () => ({
      request: async (url, config) => {
        api.probes++;
        assert.match(url, /^https:\/\//);
        assert.equal(config.usingProtocol, 0);
        assert.equal(config.usingCache, false);
        assert.equal(config.reuseConnections, false);
        assert.equal(config.usingProxy, false);
        assert.equal(config.maxRedirects, 0);
        const v6 = config.addressFamily === 6;
        if (options.googleTimeout && url.includes('gstatic.com')) {
          throw Object.assign(Error('timeout'), { code: 2300028 });
        }
        if (api.holdProbe) {
          api.holdProbe = false;
          await new Promise(resolve => { api.resumeProbe = resolve; });
        }
        if ((v6 && (options.unreachable6 || api.v6Down)) || !api.uplink || api.offline || now < (options.pathReadyAt ?? 0)) {
          throw Error('unreachable');
        }
        const address = v6 ? options.address6 ?? 'fdfe:dcba:9876::1' : options.address ?? '172.19.0.1';
        return { responseCode: options.status ?? 204, connectionExtraInfo: {
          localAddress: options.noAddress ? '' : address, localPort: options.noPort ? 0 : (v6 ? 44442 : 44441)
        }};
      },
      destroy() {}
    })
  };
  const counters = { up: 120, down: 190, answered: 1, unrelated: 'PRIVATE_STATS' };
  api.counters = counters;
  api.pathChecks = [];
  function checkOptions(cfg) {
    const parsed = JSON.parse(cfg);
    const expected = { ...store.effectiveSettings(options.emptySettings ? store.defaultSettings() : settings), bestIndex: 1 };
    queueMicrotask(() => assert.deepEqual(parsed, expected));
    return parsed;
  }
  const core = {
    connectWithOptions: async (fd, body, node, dir, cfg) => {
      const guard = cfg === '#hdy-block-lan#' || cfg === '#hdy-block#';
      const mixed = !guard && settings.serviceMode === 'proxy';
      const expected = [mixed ? -2 : api.fd, guard ? '#guard' : api.content, guard ? '#guard' :
        (api.saved || (options.auto ? '#hdy-auto#' : names[0])), app.filesDir];
      const start = { fd, body, node, config: guard ? cfg : checkOptions(cfg) };
      const stopped = api.stopped, started = api.starts.length;
      queueMicrotask(() => {
        assert.equal(stopped, started, 'overlapping Go instances');
        assert.ok(Number.isInteger(fd) && (mixed ? fd === -2 : fd > 0));
        assert.deepEqual([fd, body, node, dir], expected);
      });
      api.starts.push(start);
      if (guard) {
        if (options.delayGuard) await new Promise(resolve => { api.resumeGuard = resolve; });
        return options.guardError ?? 0;
      }
      if (options.delay) await new Promise(resolve => { api.resume = resolve; });
      return options.error ?? 0;
    },
    command: async data => {
      const { op, index, settings: cfg, speed } = JSON.parse(data);
      if (op === 'speed') api.plan = speed;
      api.commands.push(op);
      if (op === 'network') api.pathChecks.push(index);
      if (op === 'memoryPressure') {
        assert.ok([1,2].includes(index));
        if (options.holdTrim) await new Promise(resolve => { api.resumeTrim = resolve; });
        return JSON.stringify({code: 0, memory: {before: { mapped: 100 }, after: { mapped: 80 }}});
      }
      if (op.startsWith('chain')) {
        if (op === 'chainSelect') api.hop = index;
        return JSON.stringify({ code:0, selected:api.hop ?? -1, active:api.hop ?? 1, testing:op === 'chainTest',
          delays:[10,20,30,40,50,60], excluded:[4], invalid:[], other:'PRIVATE_UNEXPECTED' });
      }
      if (op === 'reload') {
        // The private options are allowed only in-process, never in a Want,
        // a common event, a public status message or the system log.
        api.reloads.push(checkOptions(cfg));
        if (options.delayReload) await new Promise(resolve => { api.resumeReload = resolve; });
        if (options.reloadThrows) throw Error('PRIVATE_RELOAD');
        return JSON.stringify({ code: options.reloadCode ?? 0, other: 'PRIVATE_UNEXPECTED' });
      }
      queueMicrotask(() => rejectLeak(data));
      if (op === 'vpnNeeds') {
        if (options.waitLogin) await new Promise(() => {});
        return JSON.stringify({ code: 0, vpn: [{ ...options.vpn, url:'PRIVATE_URL', username:'PRIVATE_USERNAME',
          revision:'PRIVATE_REVISION', password:'PRIVATE_PASSWORD' }] });
      }
      if (op === 'status' && options.provider) {
        return JSON.stringify({ code: 0, provider: options.provider(now, api), deepSearch: !!options.offer &&
          !api.commands.includes('providerSearch'), secret: 'PRIVATE_PROVIDER' });
      }
      if (op === 'providerSearch') {
        return JSON.stringify({ code: options.retryFailure ? 21 : 0 });
      }
      let code = 0;
      if (op === 'select') {
        if (options.delaySwitch) await new Promise(resolve => { api.resumeSwitch = resolve; });
        if (options.selectionFailure) {
          code = 21;
        } else {
          api.previous = api.selected;
          api.selected = index;
        }
      }
      if (op === 'rollback') {
        if (options.rollbackFailure) code = 17;
        else api.selected = api.previous;
      }
      if (op === 'test' || op === 'speed') api.testing = true;
      if (op === 'cancel') api.testing = false;
      return JSON.stringify({
        code, testing: !!api.testing, selected: api.selected, active: api.selected === -1 ? 1 : api.selected,
        distributed: options.distributed, recent: options.recent,
        delays: names.map((_, i) => i + 1), uploads: names.map((_, i) => 5432100 + i),
        downloads: names.map((_, i) => 123456789 + i), other: 'PRIVATE_UNEXPECTED'
      });
    },
    stop: async () => {
      if (options.holdStop && !api.stopped) await new Promise(resolve => { api.finishStop = resolve; });
      api.stopped++;
      return 0;
    },
    hasReply: async port => Number(!options.noReply && (port === 44441 || port === 44442)),
    stats: async () => {
      api.statsCount = (api.statsCount ?? 0) + 1;
      if (options.holdStats && api.statsCount === 1) {
        return new Promise(resolve => {
          api.resumeStats = stopped => resolve(JSON.stringify({ ...counters, stopped }));
        });
      }
      return JSON.stringify({ ...counters, ...options.stats });
    }
  };
  const log = (...args) => queueMicrotask(() => rejectLeak(args));
  const mocks = {
    './VpnLiveness': {
      VpnPresence: { Unknown: 0, Alive: 1, Absent: 2 },
      markVpnLive: (_, session) => { api.live = session; api.gone = false; },
      clearVpnLive: (_, session) => { if (api.live === session) api.live = ''; },
      inspectVpn: async (_, session) => {
        api.inspections = (api.inspections ?? 0) + 1;
        if (api.holdInspection) await new Promise(resolve => { api.continueInspection = resolve; });
        return api.live === session ? (api.gone ? 2 : 1) : 0;
      }
    },
    '@kit.AbilityKit': {
      AbilityConstant: { MemoryLevel: { MEMORY_LEVEL_LOW:1, MEMORY_LEVEL_CRITICAL:2,
        MEMORY_LEVEL_BACKGROUND_LOW:5, MEMORY_LEVEL_BACKGROUND_CRITICAL:6 } },
      appMemoryOptimizer: { evictFilePages: async files => {
        assert.deepEqual(files, ['libhdygo.so']);
        api.evictions++;
        if (options.noEviction) throw Error('unavailable');
      } },
      appManager: {
      getRunningProcessInformation: async () => api.alive ? [{ pid: 123 }] : [{ pid: 456 }]
    } },
    '@kit.ArkTS': { util: { generateRandomUUID: () => crypto.randomUUID() }, process: { pid: 123 } },
    '@kit.BasicServicesKit': { commonEventManager: events,
      systemDateTime:{TimeType:{STARTUP:0}, getUptime:() => now + (api.sleepMs || 0)} },
    '@kit.NetworkKit': { VpnExtensionAbility: class {}, vpnExtension: system, socket, http, connection },
    '@kit.CoreFileKit': { fileIo: { accessSync: () => false } },
    '@kit.PerformanceAnalysisKit': { hilog: { info: log, warn: log, error: log } },
    'libhiddify.so': { default: core },
    '@kit.ArkData': {},
    '../notifications/TunnelNotice': { TunnelNotice: class {
      foreground() {}
      enable(bundle, enabled, proxy, session, _context, stop, hold) {
        assert.equal(bundle, app.applicationInfo.name);
        if (!enabled) return this.close();
        if (api.notifying || this.closing) api.duplicateNotices++;
        api.notifying = true;
        api.noticeSession = session;
        api.noticeProxy = proxy;
        api.noticeStop = stop;
        api.noticeHold = hold;
        api.noticeOpens++;
        if (options.gateNotice) return new Promise(resolve => { api.releaseNotice = resolve; });
        return Promise.resolve();
      }
      sample() { if (api.notifying) api.notices++; }
      async close() {
        // The real TunnelNotice serializes cancellation of the shared notification ID.
        if (this.closing) return this.closing;
        if (!api.notifying) return;
        api.notifying = false;
        api.noticeClosed++;
        if (api.holdNoticeClose) {
          this.closing = new Promise(resolve => { api.releaseNoticeClose = resolve; });
          await this.closing;
          this.closing = undefined;
        }
      }
    } },
    '../profiles/ProfileStore': { AUTO_NODE: '#hdy-auto#', CHAIN_ERRORS: ['请在链式代理设置中确认服务商授权'], ProfileStore: class {
      async measurementKey() { return api.key; }
      async nativeSettings(profile, config, liveProfile, resume) {
        api.resumeIndex = resume;
        if (options.setupError) throw Error(options.setupError);
        if (options.hop) {
          profile.chainCount = 6;
          profile.chainRevision = 123;
        }
        return JSON.stringify(config);
      }
      async active() {
        api.reads = (api.reads ?? 0) + 1;
        if (options.missing) throw Error('请先添加订阅');
        if (api.reads <= options.readFailures) throw Error(options.readMessage ?? '无法读取当前配置');
        return { id: 'PRIVATE_PROFILE', content: api.content, selected: api.saved || (options.auto ? '#hdy-auto#' : names[0]),
          nodes: names, hasVpnLogin: !!options.vpn, bestIndex: 1, updatedAt: api.revision ?? options.profileRevision };
      }
      async select(id, name) {
        assert.equal(id, 'PRIVATE_PROFILE');
        if (options.storeFailure) throw Error('PRIVATE_DB_ERROR');
        api.saved = name;
      }
    } }
  };
  function load(id) {
    if (id === './ProviderOptions') id = '../settings/ProviderOptions';
    if (id === './SettingsStore') id = '../settings/SettingsStore';
    if (mocks[id]) return mocks[id];
    if (modules.has(id)) return modules.get(id);
    if (!source.has(id)) {
      const file = fs.readFileSync(path.join(vpn, id + '.ets'), 'utf8');
      source.set(id, ts.transpileModule(file, {
        compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
      }).outputText);
    }
    const exp = {};
    const cancel = id => timers.delete(id);
    new Function('exports', 'require', 'canIUse', 'setTimeout', 'setInterval', 'clearTimeout', 'clearInterval',
      source.get(id))(exp, load, () => true, schedule, (fn, ms) => schedule(fn, ms, true), cancel, cancel);
    modules.set(id, exp);
    return exp;
  }
  const store = load('../settings/SettingsStore');
  const settings = api.settings = { ...store.defaultSettings(), ipv6: true, ipv6Mode: 'prefer_ipv4',
    rules: [{ ...store.newRule(), name: 'PRIVATE_RULE' }], ...options.settings };
  store.loadSettings = async (_context, onEmpty) => {
    if (options.unreadableSettings) throw Error('PRIVATE_SETTINGS_ERROR');
    if (options.emptySettings) {
      onEmpty?.();
      return store.defaultSettings();
    }
    return store.copySettings(settings);
  };
  const Ability = load('./HiddifyVpnAbility').default;
  const { VpnController, VpnState } = load('./VpnController');
  api.attach = async () => {
    api.ui = new VpnController((state, detail) => {
      rejectLeak(detail);
      api.detail = detail;
      states.push(VpnState[state]);
    }, (up, down) => samples.push([up, down]));
    api.logins = [];
    api.offers = [];
    api.ui.onProviderOffer = token => api.offers.push(token);
    api.ui.proxyMode = () => settings.serviceMode === 'proxy' && !settings.killSwitch;
    if (!options.card) api.ui.protectionRequested = () => !!settings.killSwitch;
    api.ui.onVpnLogin = (raw, session) => {
      api.loginSession = session;
      api.logins.push(JSON.parse(raw));
    };
    await api.ui.attach(app);
    await flush();
  };
  api.expect = state => assert.equal(states.at(-1), state, states.join(' > '));
  api.node = async (op, index = -1, detail = '') => JSON.parse(await api.ui.nodeCommand(op, index, detail));
  api.staleStatus = phase => {
    const channel = load('./VpnChannel');
    deliver(channel.STATUS, { bundleName:app.applicationInfo.name, code:channel.Signal[phase],
      data:api.requested.session, parameters:{detail:'dual::::notify'} });
  };
  api.staleSample = () => {
    const channel = load('./VpnChannel');
    deliver(channel.STATUS, { bundleName:app.applicationInfo.name, code:channel.Signal.Stats,
      data:api.requested.session, parameters:{detail:JSON.stringify(counters)} });
  };
  api.staleQuery = () => {
    const channel = load('./VpnChannel');
    channel.notify(app.applicationInfo.name, channel.COMMAND, crypto.randomUUID(), channel.Signal.Query);
  };
  api.updatedRules = () => {
    const channel = load('./VpnChannel');
    channel.notify(app.applicationInfo.name, channel.COMMAND, '', channel.Signal.RulesUpdated);
  };
  api.removed = () => load('./VpnChannel').stopVpnOnExit(app);
  api.kill = () => peerClosed();
  api.killExtension = () => {
    const channel = load('./VpnChannel');
    for (const sub of listeners.keys()) {
      if (sub.events.includes(channel.COMMAND)) listeners.delete(sub);
    }
    extension.phase = channel.Signal.Closed;
    extension = undefined;
    peerClosed = () => {};
    api.gone = true;
    api.destroyed++;
    api.stopped++;
    api.fd = undefined;
  };
  api.revoke = () => extension.onDestroy();
  return api;
}

let pendingTest = '';
async function check(name, options, test) {
  pendingTest = name;
  const app = simulation(options);
  await app.attach();
  app.losePhase = options.losePhase;
  if (options.card) app.background();
  await app.ui.connect(options.card ? {notify:!!app.settings.notify,killSwitch:!!app.settings.killSwitch,
    hold:!!app.settings.killSwitch && app.settings.killSwitchHold !== false} : undefined);
  await app.advance(0);
  await test(app);
  if (['Connected', 'Blocked'].includes(app.states.at(-1)) && app.destroyed < app.sockets) {
    await app.ui.disconnect();
    await app.advance(0);
    app.expect('Idle');
  }
  assert.equal(app.destroyed, app.sockets);
  assert.equal(app.stopped, app.starts.length);
  assert.equal(app.duplicateNotices, 0);
  app.ui.detach();
  console.log('PASS', name);
  pendingTest = '';
}

async function main() {
  await check('memory: ignore visibility, coalesce signals and unhook callback id zero', {}, async app => {
    app.expect('Connected');
    assert.equal(app.memory.size, 1);
    const old = app.memory.get(0);
    const trims = () => app.commands.filter(op => op === 'memoryPressure').length;
    for (const level of [0, 3, 4, 7]) app.pressure(level);
    assert.equal(trims(), 0);
    app.pressure(1);
    await app.advance(100);
    app.pressure(2);
    app.pressure(5);
    app.pressure(6);
    assert.equal(trims(), 1);
    assert.equal(app.evictions, 1);
    await app.advance(31000);
    app.pressure(5);
    await app.advance(0);
    assert.equal(trims(), 2);
    app.expect('Connected');
    await app.ui.disconnect();
    await app.advance(0);
    assert.equal(app.memory.size, 0);
    old.onMemoryLevel(2);
    assert.equal(trims(), 2);
  });
  await check('memory: pressure during teardown cannot restart VPN', {holdTrim:true,noEviction:true}, async app => {
    app.pressure(6);
    app.revoke();
    await app.advance(0);
    assert.equal(app.memory.size, 0);
    app.resumeTrim();
    await app.advance(0);
    app.expect('Idle');
    assert.equal(app.starts.length, 1);
  });
  await check('memory: unsupported listener is optional', {noMemoryObserver:true}, async app => {
    app.expect('Connected');
    assert.equal(app.memory.size, 0);
  });
  await check('proxy-only: no VPN, same private selection, live updates, notice, exit', {
    settings: { serviceMode: 'proxy', notify: true, localProxyAuth: true, lanSharingPassword: 'PRIVATE_SECRET' }
  }, async app => {
    app.expect('Connected');
    assert.equal(app.sockets, 0);
    assert.equal(app.probes, 0);
    assert.equal(app.starts[0].fd, -2);
    assert.equal(app.starts[0].config.lanSharingPassword, 'PRIVATE_SECRET');
    assert.equal(app.ui.activeRoute(), routeKey);
    assert.equal(app.noticeOpens, 0);
    assert.deepEqual(app.samples.at(-1), [120, 190]);
    const session = app.ui.settingsSession();
    assert.equal(app.ui.noticeMatches(session), true);
    assert.equal((await app.node('select', 1)).code, 0);
    assert.equal(app.saved, 'PRIVATE_NODE1');
    app.settings.mixedPort = 23456;
    app.ui.reload(true);
    await app.advance(0);
    app.expect('Connected');
    assert.equal(app.starts.at(-1).config.mixedPort, 23456);
    assert.equal(app.ui.settingsSession(), session);
    app.updatedRules();
    await app.advance(0);
    assert.equal(app.reloads.length, 1);
    app.expect('Connected');
    app.background();
    app.network(12);
    await app.advance(1900);
    assert.equal(app.notifying, true);
    assert.equal(app.noticeOpens, 1);
    assert.equal(app.noticeProxy, true);
    assert.equal(app.noticeSession, session);
    app.foreground();
    await app.advance(0);
    assert.equal(app.notifying, false);
    assert.equal(app.noticeClosed, 1);
    assert.equal(app.ui.settingsSession(), session);
    assert.equal(app.probes, 0);
    assert.ok(app.commands.includes('network'));
    app.removed();
    await app.advance(0);
    app.expect('Idle');
    assert.equal(app.notifying, false);
    assert.equal(app.ui.noticeMatches(session), false);
  });
  await check('proxy-only: refuse no listener and no fallback to VPN', {
    settings: { serviceMode: 'proxy', enableMixedPort: false }
  }, app => {
    app.expect('Failed');
    assert.equal(app.starts.length, 0);
    assert.equal(app.sockets, 0);
  });
  await check('proxy-only: cancelled start cannot reopen a listener', {
    settings: { serviceMode: 'proxy' }, delay: true
  }, async app => {
    app.expect('Starting');
    await app.ui.disconnect();
    app.resume();
    await app.advance(0);
    app.expect('Idle');
    assert.equal(app.stopped, 1);
  });
  await check('proxy-only: switch from VPN and back with one core', {}, async app => {
    app.expect('Connected');
    app.settings.serviceMode = 'proxy';
    app.ui.restart(app.ui.settingsSession(), true);
    await app.advance(0);
    app.expect('Connected');
    assert.equal(app.starts.at(-1).fd, -2);
    assert.equal(app.destroyed, 1);
    app.settings.serviceMode = 'tun';
    app.ui.restart(app.ui.settingsSession(), true);
    await app.advance(0);
    app.expect('Connected');
    assert.equal(app.sockets, 2);
    assert.ok(app.starts.at(-1).fd > 0);
  });
  await check('proxy-only: cancellation waits for in-flight core replacement', {
    settings: { serviceMode: 'proxy' }, holdStop: true
  }, async app => {
    app.ui.reload(true);
    await app.advance(0);
    app.expect('Reloading');
    await app.ui.disconnect();
    await app.advance(0);
    app.expect('Stopping');
    app.finishStop();
    await app.advance(0);
    app.expect('Idle');
    assert.equal(app.starts.length, 1);
    assert.equal(app.stopped, 1);
  });
  await check('IPv4, counters, suspended UI and reattachment', {}, async app => {
    app.expect('Connected');
    assert.equal(app.ui.activeRoute(), routeKey);
    app.ui.detach();
    assert.equal(app.ui.activeRoute(), '');
    await app.advance(45000);
    assert.equal(app.stopped, 0);
    await app.attach();
    app.expect('Connected');
    assert.equal(app.ui.activeRoute(), routeKey);
    await app.advance(2100);
    assert.deepEqual(app.samples.at(-1), [120, 190]);
  });
  await check('IPv6', { address6: 'fdfe:dcba:9876:0000:0000:0000:0000:0001' }, app => {
    app.expect('Connected');
    assert.equal(app.probes, 2);
  });
  await check('IPv6 bypass', { address6: '2001:db8::1' }, app => app.expect('Failed'));
  await check('no verified local port', { noPort: true }, app => app.expect('Failed'));
  await check('missing core confirmation with a TUN address is not proof of bypass', { noReply: true }, app => {
    app.expect('Failed');
    assert.match(app.detail, /无法确认/);
    assert.doesNotMatch(app.detail, /未通过 VPN/);
    assert.ok(app.ui.incidents.rows.some(row => row.message.includes('未确认隧道回包')));
    assert.ok(app.ui.incidents.rows.every(row => !row.message.includes('物理网卡')));
  });
  await check('physical source remains a bypass even when the core cannot confirm it',
    { address: '10.0.0.2', noReply: true }, app => {
      app.expect('Failed');
      assert.match(app.detail, /未通过 VPN/);
      assert.ok(app.ui.incidents.rows.some(row => row.message.includes('物理网卡')));
    });
  await check('IPv4 with no IPv6 connectivity', { unreachable6: true }, app => {
    app.expect('Connected');
    assert.equal(app.probes, 3);
    assert.equal(app.detail, 'IPv6 暂时不可用');
  });
  await check('IPv6 second endpoint proves the same family', { googleTimeout: true }, app => {
    app.expect('Connected');
    assert.equal(app.probes, 3);
    assert.equal(app.detail, '');
  });
  await check('IPv4 cannot stand in for IPv6', { address6: '172.19.0.1' }, app => app.expect('Failed'));
  await check('a warming exit can restore IPv6 without restarting the tunnel', {}, async app => {
    app.v6Down = true;
    app.ui.recheck();
    await app.advance(100);
    assert.equal(app.detail, 'IPv6 暂时不可用');
    app.v6Down = false;
    await app.advance(2600);
    assert.equal(app.detail, '');
    assert.equal(app.probes, 7);
    assert.deepEqual(app.ui.incidents.rows.map(r => r.message), ['隧道验证恢复正常', 'IPv6 暂时不可用']);
    app.expect('Connected');
  });
  await check('permanent missing family cannot create a retry loop', { unreachable6: true }, async app => {
    await app.advance(60000);
    assert.equal(app.probes, 6);
    assert.equal(app.detail, 'IPv6 暂时不可用');
    assert.deepEqual(app.ui.incidents.rows.map(r => r.message), ['IPv6 暂时不可用']);
  });
  await check('system resolver keeps both address families on the proven site',
    { settings: { dns: 'local' }, googleTimeout: true }, app => {
      app.expect('Connected');
      assert.equal(app.probes, 2);
      assert.equal(app.detail, '');
    });
  await check('fallback bypass', { googleTimeout: true, address6: '2001:db8::1' }, app => app.expect('Failed'));
  await check('204 on physical interface', { address: '10.0.0.2' }, app => app.expect('Failed'));
  await check('unexpected response', { status: 200 }, app => app.expect('Failed'));
  await check('missing address with proof', { noAddress: true }, async app => {
    await app.advance(2500);
    app.expect('Connected');
  });
  await check('missing address without proxy reply', { noAddress: true, noReply: true }, async app => {
    await app.advance(5000);
    app.expect('Failed');
  });
  await check('authorization denied', { deny: true }, app => app.expect('Failed'));
  for (const action of ['ready', 'cancel', 'slow']) {
    pendingTest = 'card transfer preparation before VPN dispatch: ' + action;
    const app = simulation({gateNotice:true, settings:{notify:true}});
    await app.attach();
    app.background();
    const start = app.ui.connect({notify:true, killSwitch:false, hold:false});
    await app.advance(0);
    app.expect('Starting');
    assert.equal(app.requested, undefined);
    assert.equal(app.noticeOpens, 1);
    if (action === 'cancel') app.noticeStop();
    if (action === 'slow') await app.advance(1600);
    if (action === 'slow') app.expect('Connected');
    app.releaseNotice();
    await start;
    await app.advance(0);
    if (action === 'cancel') {
      app.expect('Idle');
      assert.equal(app.requested, undefined);
      assert.equal(app.extensionStops, undefined);
    } else {
      app.expect('Connected');
      assert.equal(app.noticeAtDispatch, true);
      assert.equal(app.noticeOpens, 1);
      await app.ui.disconnect();
      await app.advance(0);
    }
    await app.advance(35000);
    app.expect('Idle');
    assert.equal(app.noticeClosed, 1);
    assert.equal(app.destroyed, app.sockets);
    app.ui.detach();
    console.log('PASS', pendingTest);
    pendingTest = '';
  }
  await check('card: authorization denial releases the early task', {
    card:true, deny:true, settings:{notify:true,killSwitch:true}
  }, async app => {
    app.expect('Failed');
    assert.equal(app.noticeAtDispatch, true);
    assert.equal(app.noticeHold, true);
    assert.equal(app.noticeClosed, 1);
    assert.equal(app.sockets, 0);
  });
  await check('card: disabled notifications stay disabled', {card:true, settings:{notify:false}}, async app => {
    app.expect('Connected');
    assert.equal(app.noticeAtDispatch, false);
    assert.equal(app.noticeOpens, 0);
  });
  await check('late startup events cannot restart a disconnected card', {card:true, settings:{notify:true}}, async app => {
    app.expect('Connected');
    await app.ui.disconnect();
    await app.advance(0);
    app.expect('Idle');
    const probes = app.probes;
    for (const phase of ['Starting','Ready','Verified','Guarding','Blocked','Reloading']) app.staleStatus(phase);
    await app.advance(35000);
    app.expect('Idle');
    assert.equal(app.probes, probes);
    assert.equal(app.noticeOpens, 1);
  });
  await check('rapid automatic reconnect rejects the old stop and recovers after suspension',
    {card:true,auto:true,settings:{notify:true}}, async app => {
      app.expect('Connected');
      const oldStop = app.noticeStop;
      await app.ui.disconnect();
      await app.advance(2800);
      app.expect('Idle');
      app.freezeAtAuto = true;
      await app.ui.connect({notify:true,killSwitch:false,hold:false});
      await app.advance(0);
      oldStop();
      await app.advance(29900);
      app.expect('Starting');
      app.sleepMs = 53000;
      app.dropStatus = false;
      await app.advance(500);
      app.expect('Connected');
      assert.equal(app.noticeOpens, 2);
      assert.equal(app.sockets, 2);
      assert.equal(app.destroyed, 1);
    });
  await check('card: a lost guard report cannot turn a timeout into an explicit disconnect',
    {card:true,freezeAtGuard:true,settings:{killSwitch:true,killSwitchHold:false,notify:true}}, async app => {
      app.expect('Starting');
      await app.advance(29900);
      app.sleepMs = 53000;
      await app.advance(19000);
      app.expect('Unconfirmed');
      assert.ok(app.signals.includes('Fault'));
      assert.ok(!app.signals.includes('Stop'));
      assert.equal(app.destroyed, 0);
      app.dropStatus = false;
      app.foreground();
      await app.advance(1000);
      app.expect('Blocked');
    });
  await check('a second overdue timeout cannot keep an unverified card alive indefinitely',
    {card:true,freezeAtReady:true,settings:{notify:false}}, async app => {
      await app.advance(29900);
      app.sleepMs = 53000;
      app.dropStatus = false;
      app.holdProbe = true;
      await app.advance(200);
      app.expect('Starting');
      const queries = app.signals.filter(item => item === 'Query').length;
      app.sleepMs += 40000;
      await app.advance(35000);
      app.expect('Failed');
      assert.equal(app.signals.filter(item => item === 'Query').length, queries);
      app.resumeProbe();
      await app.advance(1000);
      app.expect('Failed');
    });
  for (const mode of ['ready', 'probe', 'unresponsive']) {
    await check('card: overdue deadline after process thaw during ' + mode, {
      card:true, freezeAtReady:mode !== 'probe', holdFirst:mode === 'probe', settings:{notify:true}
    }, async app => {
      app.expect('Starting');
      await app.advance(29900);
      app.expect('Starting');
      app.sleepMs = 53000;
      app.dropStatus = mode === 'unresponsive';
      await app.advance(200);
      if (mode === 'unresponsive') {
        app.expect('Starting');
        await app.advance(7000);
        app.expect('Failed');
        assert.equal(app.noticeClosed, 1);
        return;
      }
      app.expect('Connected');
      assert.equal(app.noticeOpens, 1);
      assert.equal(app.sockets, 1);
      assert.equal(app.stopped, 0);
      assert.ok(app.probes >= 2);
      if (mode === 'probe') app.resumeProbe();
      await app.advance(5000);
      app.expect('Connected');
    });
  }
  for (const losePhase of ['Awaiting', 'Activate', 'AutoReady', 'Ready']) {
    await check('card recovers a dropped ' + losePhase + ' without duplicating the tunnel',
      { card:true, auto:losePhase === 'AutoReady', losePhase }, async app => {
        await app.advance(4000);
        app.expect('Connected');
        assert.equal(app.losePhase, '');
        assert.equal(app.sockets, 1);
        assert.equal(app.probes, 2);
        assert.equal(app.stopped, 0);
        assert.equal(app.samples.length, 0);
      });
  }
  await check('card authenticates a rebuilt Want without a foreground transition',
    { card:true, want:() => ({}), dropFirstActivation:true }, async app => {
      await app.advance(1500);
      app.expect('Connected');
      assert.ok(app.activationLost);
      assert.equal(app.sockets, 1);
      app.dropStatus = true;
      await app.advance(45000);
      assert.equal(app.stopped, 0);
      app.dropStatus = false;
      app.foreground();
      await app.advance(1000);
      app.expect('Connected');
      assert.equal(app.probes, 4);
    });
  await check('a closed owner socket requires a second signal before ending a headless tunnel',
    {card:true}, async app => {
      app.expect('Connected');
      app.lostPeer();
      await app.advance(6000);
      app.expect('Connected');
      assert.equal(app.stopped, 0);
    });
  await check('a headless tunnel cannot appear connected after both IPC channels disappear',
    {card:true, settings:{notify:true}}, async app => {
      app.expect('Connected');
      app.dropStatus = true;
      app.lostPeer();
      await app.advance(250);
      app.staleSample();
      await app.advance(10000);
      app.expect('Failed');
      assert.equal(app.destroyed, 1);
      assert.equal(app.noticeClosed, 1);
      assert.match(app.detail, /扩展连接已中断/);
      assert.match(app.ui.incidents.rows[0].message, /扩展连接已中断/);
    });
  await check('a late peer event never stops the new session', {card:true}, async app => {
    const late = app.lostPeer;
    await app.ui.disconnect();
    await app.advance(0);
    await app.ui.connect({notify:false, killSwitch:false, hold:false});
    await app.advance(0);
    app.dropStatus = true;
    late();
    await app.advance(10000);
    app.expect('Connected');
    app.dropStatus = false;
    assert.equal(app.stopped, 1);
  });
  for (const missing of ['Reload', 'Reloading', 'Ready']) {
    await check('reloading recovers a lost ' + missing + ' without reloading twice', {}, async app => {
      app.losePhase = missing;
      app.ui.reload();
      await app.advance(39000);
      app.expect('Connected');
      assert.equal(app.losePhase, '');
      assert.equal(app.reloads.length, 1);
      assert.equal(app.probes, 4);
      assert.equal(app.stopped, 0);
    });
  }
  await check('a foreground replacement racing a rule reload waits for its own verified route',
    { delayReload:true }, async app => {
      app.updatedRules();
      app.ui.reload(true);
      await app.advance(0);
      app.expect('Reloading');
      app.resumeReload();
      await app.advance(3500);
      app.expect('Connected');
      assert.equal(app.starts.length, 2);
      assert.equal(app.probes, 4);
      assert.equal(app.sockets, 1);
    });
  await check('a lost background protection command is retried without foregrounding the app',
    {card:true, settings:{killSwitch:true, notify:true}, noReply:true, losePhase:'Fault'}, async app => {
      await app.advance(12000);
      app.expect('Blocked');
      assert.equal(app.starts.length, 2);
      assert.equal(app.destroyed, 0);
    });
  await check('card never spins forever on a lost protection channel',
    {card:true, settings:{killSwitch:true}, noReply:true, losePhase:'Fault'}, async app => {
      app.dropCommands = true;
      await app.advance(20000);
      app.expect('Unconfirmed');
      assert.equal(app.destroyed, 0);
      app.dropCommands = false;
      app.foreground();
      await app.advance(1000);
      app.expect('Blocked');
    });
  for (const key of ['both','session','owner']) {
    await check('first system authorization omitted ' + key + ' and requires live ownership confirmation',
      { want: ({parameters}) => key === 'both' ? {} : {parameters: key === 'owner' ?
        {session:parameters.session} : {owner:parameters.owner}} }, async app => {
        app.expect('Connected');
        assert.equal(app.ui.connectedSession(), app.requested.session);
        assert.equal(app.sockets,1);
        assert.deepEqual(app.signals.filter(op => ['ConfirmOwner','Activate'].includes(op)), ['ConfirmOwner','Activate']);
        await app.advance(11000);
        app.expect('Connected');
        assert.equal(app.sockets,1);
      });
  }
  await check('missing Want waits for the foreground and retries a lost activation independently',
    {want:() => ({}), backgroundFirst:true, dropFirstActivation:true}, async app => {
      app.expect('Starting');
      assert.equal(app.sockets,0);
      app.foreground();
      await app.advance(750);
      assert.equal(app.sockets,0);
      await app.advance(750);
      app.expect('Connected');
      assert.equal(app.sockets,1);
    });
  for (const [name, options] of Object.entries({
    challenge:{staleOwner:true}, activation:{staleActivation:true}, invalidOwner:{rejectOwner:true},
    otherSession:{want:() => ({parameters:{session:crypto.randomUUID()}})},
    otherOwner:{want:() => ({parameters:{owner:234}})},
    malformed:{want:() => ({parameters:{session:'no'}})}
  })) {
    await check('unbound extension expires without a TUN after ' + name, {want:() => ({}), ...options}, async app => {
      await app.advance(11000);
      assert.ok(app.extensionStops > 0);
      assert.equal(app.sockets,0);
      assert.equal(app.starts.length,0);
    });
  }
  for (const action of ['disconnect','detach']) {
    await check('no late first authorization after ' + action, {want:() => ({}), backgroundFirst:true}, async app => {
      app.expect('Starting');
      await app.ui[action]();
      app.foreground();
      await app.advance(11000);
      assert.equal(app.sockets,0);
      assert.equal(app.starts.length,0);
      assert.ok(app.extensionStops > 0);
    });
  }
  await check('one process observer across reconnects', {}, async app => {
    for (let i = 0; i < 3; i++) {
      app.expect('Connected');
      await app.ui.disconnect();
      await app.advance(0);
      app.expect('Idle');
      await app.ui.connect();
      await app.advance(0);
    }
    app.expect('Connected');
    assert.equal(app.observers, 1);
    assert.equal(app.off, undefined);
  });
  await check('profile missing', { missing: true }, app => {
    app.expect('Failed');
    assert.equal(app.reads, 1);
    assert.equal(app.detail, '请先添加订阅');
  });
  await check('a private storage error does not imply an empty subscription', {
    readFailures: 1, readMessage: 'PRIVATE_ERROR'
  }, app => {
    app.expect('Failed');
    assert.equal(app.detail, '暂时无法读取当前配置，请重试');
  });
  await check('retry encrypted profile reads inside the captured TUN', {
    settings: {killSwitch: true}, readFailures: 2
  }, async app => {
    app.expect('Starting');
    assert.equal(app.sockets, 1);
    await app.advance(999);
    assert.equal(app.starts.length, 0);
    await app.advance(1);
    app.expect('Connected');
    assert.equal(app.reads, 3);
    assert.equal(app.sockets, 1);
  });
  await check('an unavailable encrypted store retains protection and reports its own cause', {
    settings: {killSwitch: true}, readFailures: 3, readMessage: '无法打开配置库，请解锁设备后重试'
  }, async app => {
    await app.advance(1000);
    app.expect('Blocked');
    assert.match(app.detail, /配置库暂时不可用/);
    assert.equal(app.destroyed, 0);
    assert.equal(app.probes, 0);
    app.ui.reload(true);
    await app.advance(0);
    app.expect('Connected');
    assert.equal(app.sockets, 1);
  });
  await check('stop while retrying profile read does not start a late engine', {
    settings: {killSwitch: true}, readFailures: 1
  }, async app => {
    await app.ui.disconnect();
    await app.advance(1500);
    app.expect('Idle');
    assert.equal(app.reads, 1);
    assert.equal(app.starts.length, 0);
  });
  await check('protected card startup refuses an empty settings row', {
    card: true, settings: {killSwitch: true}, emptySettings: true
  }, app => {
    app.expect('Failed');
    assert.equal(app.starts.length, 0);
    assert.equal(app.detail, '暂时无法读取连接设置，请重试');
  });
  for (const card of [false, true]) {
    await check('protection survives omitted authorization parameters and activation retry, card=' + card, {
      card, want: () => ({}), dropFirstActivation: true, settings: {killSwitch: true}, emptySettings: true
    }, async app => {
      assert.equal(app.requested.expectGuard, true);
      assert.ok(app.activationLost);
      await app.advance(2000);
      app.expect('Failed');
      assert.equal(app.sockets, 0);
      assert.equal(app.starts.length, 0);
      assert.equal(app.detail, '暂时无法读取连接设置，请重试');
    });
  }
  await check('a new user without stored settings may still use the defaults', {
    want: () => ({}), emptySettings: true, unreachable6: true
  }, async app => {
    app.expect('Connected');
    app.ui.reload();
    await app.advance(0);
    app.expect('Connected');
    assert.equal(app.sockets, 1);
  });
  for (const queued of [false, true]) {
    const options = {delayReload: queued};
    await check('enabling protection rejects missing settings, queued=' + queued, options, async app => {
      app.expect('Connected');
      if (queued) {
        app.ui.reload();
        await app.advance(0);
        app.expect('Reloading');
      }
      app.settings.killSwitch = true;
      options.emptySettings = true;
      app.losePhase = 'Reload';
      app.ui.reload(true);
      app.ui.protectionRequested = undefined; // page detached before the retry
      if (queued) app.resumeReload();
      await app.advance(1500);
      expectBlock(app);
      assert.equal(app.detail, '暂时无法读取连接设置，请重试');
      assert.equal(app.losePhase, '');
      app.ui.reload(true);
      await app.advance(0);
      expectBlock(app);
      options.emptySettings = false;
      app.settings.killSwitch = false; // valid explicit change wins over the previous request
      app.ui.reload(true);
      await app.advance(0);
      app.expect('Connected');
      assert.equal(app.starts.at(-1).config.killSwitch, false);
      assert.equal(app.sockets, 1);
    });
  }
  const pendingGuard = {delayReload: true};
  await check('a rules-only read cannot consume a queued protection request', pendingGuard, async app => {
    // The rules update reads the old unprotected row. The UI has already
    // requested its replacement by the time the earlier read completes.
    app.updatedRules();
    app.ui.protectionRequested = () => true;
    app.ui.reload(true);
    await app.advance(0);
    app.expect('Reloading');
    assert.equal(app.reloads[0].killSwitch, false);
    pendingGuard.emptySettings = true;
    app.resumeReload();
    await app.advance(0);
    expectBlock(app);
    assert.equal(app.detail, '暂时无法读取连接设置，请重试');
  });
  for (const key of ['emptySettings', 'unreadableSettings']) {
    const reload = { settings: {killSwitch: true} };
    await check('a failed protected reload keeps the TUN: ' + key, reload, async app => {
      app.expect('Connected');
      reload[key] = true;
      app.ui.reload();
      await app.advance(0);
      app.expect('Blocked');
      assert.equal(app.destroyed, 0);
      assert.match(app.detail, /暂时无法读取连接设置/);
    });
  }
  await check('apply a new subscription once, only after the previous VPN closed', {}, async app => {
    const old = app.ui.connectedSession();
    assert.ok(old);
    app.ui.restart(old);
    app.ui.restart(old);
    await app.advance(0);
    app.expect('Connected');
    assert.equal(app.sockets, 2);
    assert.equal(app.stopped, 1);
    assert.equal(app.destroyed, 1);
    assert.notEqual(app.ui.connectedSession(), old);
    app.ui.restart(old);
    await app.advance(0);
    assert.equal(app.sockets, 2);
  });
  await check('manual disconnect cancels a queued subscription reconnect', {}, async app => {
    const old = app.ui.connectedSession();
    app.ui.restart(old);
    await app.ui.disconnect();
    await app.advance(0);
    app.expect('Idle');
    assert.equal(app.sockets, 1);
    app.ui.restart(old);
    app.ui.restart('');
    await app.advance(10000);
    app.expect('Idle');
  });
  await check('page closes during subscription restart', {}, async app => {
    app.ui.restart(app.ui.connectedSession());
    app.ui.detach();
    await app.advance(10000);
    assert.equal(app.sockets, 1);
    assert.equal(app.stopped, 1);
  });
  const providerSettings = { chainStatus: 'unblocker', chainMode: 'warp_auto', chainConsent: 'warp', notify: true };
  await check('provider offers one retry, ignores a stale response and verifies HTTPS on the same TUN', {
    settings: providerSettings, offer: true,
    provider: (_, api) => api.commands.includes('providerSearch') ? 'ready' : 'failed'
  }, async app => {
    app.expect('Starting');
    assert.equal(app.offers.length, 1);
    app.ui.answerProvider(crypto.randomUUID(), 'deep');
    await app.advance(2000);
    assert.ok(!app.commands.includes('providerSearch'));
    app.ui.answerProvider(app.offers[0], 'deep');
    app.ui.answerProvider(app.offers[0], 'deep');
    await app.advance(3000);
    app.expect('Connected');
    assert.equal(app.commands.filter(op => op === 'providerSearch').length, 1);
    assert.equal(app.sockets, 1);
    assert.equal(app.starts.length, 1);
    assert.equal(app.probes, 2);
  });
  await check('automatic region fallback rebuilds Psiphon on the same TUN', {
    settings: { ...providerSettings, chainMode: 'psiphon', chainConsent: 'psiphon', psiphonRegion: 'JP' },
    offer: true, provider: (_, api) => api.starts.at(-1).config.psiphonRegion ? 'failed' : 'ready'
  }, async app => {
    app.expect('Starting');
    app.settings.psiphonRegion = '';
    app.ui.answerProvider(app.offers[0], 'any');
    await app.advance(3000);
    app.expect('Connected');
    assert.equal(app.sockets, 1);
    assert.equal(app.starts.length, 2);
    assert.equal(app.starts[0].fd, app.starts[1].fd);
    assert.equal(app.starts[1].config.psiphonRegion, '');
    assert.equal(app.probes, 2);
    assert.ok(!app.commands.includes('providerSearch'));
  });
  await check('provider retry refusal never starts a discovery or an HTTPS probe', {
    settings: providerSettings, offer: true, provider: () => 'failed'
  }, async app => {
    app.ui.answerProvider(app.offers[0], 'cancel');
    await app.advance(2000);
    app.expect('Failed');
    assert.equal(app.probes, 0);
    assert.ok(!app.commands.includes('providerSearch'));
  });
  await check('an accepted region change wins over a late ready notification', {
    settings: { ...providerSettings, chainMode: 'psiphon', chainConsent: 'psiphon', psiphonRegion: 'DE' },
    offer: true, provider: (_, api) => api.settings.psiphonRegion ? 'failed' : 'ready'
  }, async app => {
    app.settings.psiphonRegion = '';
    app.ui.answerProvider(app.offers[0], 'any');
    await app.advance(3000);
    app.expect('Connected');
    assert.equal(app.sockets, 1);
    assert.equal(app.starts.length, 2);
    assert.equal(app.starts[1].config.psiphonRegion, '');
  });
  await check('provider waits for readiness then requires tunnel proof', {
    settings: providerSettings, provider: time => time < 8000 ? 'registering' : time < 42000 ? 'connecting' : 'ready'
  }, async app => {
    app.expect('Starting');
    assert.match(app.detail, /注册/);
    await app.advance(35000);
    app.expect('Starting');
    assert.equal(app.probes, 0);
    assert.equal(app.notices, 0);
    app.ui.detach();
    await app.attach();
    app.expect('Starting');
    await app.advance(8000);
    app.expect('Connected');
    assert.equal(app.probes, 2);
    assert.equal(app.ui.activeRoute(), routeKey);
  });
  await check('provider ready cannot replace HTTPS validation', {
    settings: providerSettings, provider: () => 'ready', noReply: true
  }, app => app.expect('Failed'));
  await check('cancel while provider searches releases the TUN immediately', {
    settings: { ...providerSettings, chainMode: 'psiphon', chainConsent: 'psiphon' }, provider: () => 'searching'
  }, async app => {
    assert.match(app.detail, /查找/);
    await app.ui.disconnect();
    await app.advance(0);
    app.expect('Idle');
    assert.equal(app.destroyed, 1);
    await app.advance(6000);
    assert.equal(app.commands.length, 1);
    assert.equal(app.probes, 0);
  });
  await check('provider deadline is bounded across status changes', {
    settings: providerSettings, provider: time => time % 2000 ? 'connecting' : 'registering'
  }, async app => {
    await app.advance(191000);
    app.expect('Failed');
    assert.match(app.detail, /超时/);
    assert.equal(app.probes, 0);
  });
  for (const stage of ['failed', '', 'PRIVATE_UNKNOWN']) {
    await check('provider rejects unavailable or unexpected status', {
      settings: providerSettings, provider: () => stage
    }, app => {
      app.expect('Failed');
      assert.equal(app.probes, 0);
    });
  }
  for (const error of [28, 29]) {
    await check('provider setup error ' + error, { settings: providerSettings, error }, app => {
      app.expect('Failed');
      assert.match(app.detail, /服务商/);
    });
  }
  for (const setupError of ['请在链式代理设置中确认服务商授权', 'PRIVATE_ERROR']) {
    await check('provider preflight rejects invalid consent before creating TUN', {
      settings: providerSettings, setupError
    }, app => {
      app.expect('Failed');
      assert.equal(app.sockets, 0);
    });
  }
  await check('invalid selection', { error: 14 }, app => app.expect('Failed'));
  await check('balanced connections have no unique active node, manual selection is still exact',
    { auto: true, distributed: true, recent: 0 }, async app => {
      await app.advance(3500);
      app.expect('Connected');
      const auto = await app.node('status');
      assert.equal(auto.distributed, true);
      assert.equal(auto.active, -1);
      assert.equal(auto.recent, 0);
      const manual = await app.node('select', 0);
      assert.equal(manual.distributed, false);
      assert.equal(manual.active, 0);
      assert.equal(manual.recent, -1);
      assert.equal((await app.node('select', -1)).distributed, true);
    });
  await check('automatic start waits for first usable route', { card: true, auto: true, pathReadyAt: 2100,
    settings: { notify: true } }, async app => {
    app.expect('Starting');
    await app.advance(2000);
    app.expect('Starting');
    // The extension owns the routes before automatic selection finishes.
    // Start dataTransfer now so a background card can finish both probes.
    assert.equal(app.notifying, true);
    assert.ok(app.notices > 0);
    await app.advance(1600);
    app.expect('Connected');
    assert.equal((await app.node('status')).selected, -1);
    assert.equal(app.sockets, 1);
    assert.equal(app.stopped, 0);
  });
  await check('automatic startup deadline is not extended by retries',
    { auto: true, pathReadyAt: 31000 }, async app => {
      await app.advance(29900);
      app.expect('Starting');
      await app.advance(200);
      app.expect('Failed');
      assert.ok(app.probes > 2 && app.probes <= 24);
    });
  await check('manual cold start returns immediately on failure', { pathReadyAt: 2100 },
    app => app.expect('Failed'));
  const vpn = {key: '1'.repeat(64), profile: crypto.randomUUID(), protocol: 'sstp-client',
    fingerprint: 'FA:'.repeat(31) + 'FA', changed: true};
  for (const killSwitch of [false, true]) {
    await check('early VPN login error reaches the correct profile without leaking credentials, guard=' + killSwitch,
      { pathReadyAt: 2100, vpn, settings: { killSwitch } }, app => {
        app.expect(killSwitch ? 'Blocked' : 'Failed');
        assert.deepEqual(app.logins, [[vpn]]);
      });
    await check('trust replaces a failing startup probe on the same TUN, guard=' + killSwitch,
      { holdFirst:true, vpn, settings: { killSwitch } }, async app => {
        await app.advance(900);
        app.expect('Starting');
        assert.ok(app.loginSession);
        assert.equal(app.ui.retryLogin(app.loginSession), true);
        assert.equal(app.ui.retryLogin(app.loginSession), false);
        await app.advance(0);
        app.expect('Connected');
        app.resumeProbe();
        await app.advance(0);
        app.expect('Connected');
        assert.equal(app.sockets, 1);
        assert.equal(app.destroyed, 0);
        assert.equal(app.starts.length, 2);
      });
  }
  for (const stage of ['holdStop','holdRelease','closed']) {
    await check('trust overlaps an authentication failure at ' + stage,
      { pathReadyAt:500, vpn, [stage]:true }, async app => {
        app.expect(stage === 'closed' ? 'Failed' : 'Stopping');
        await app.advance(600);
        assert.ok(app.loginSession);
        assert.equal(app.ui.retryLogin(app.loginSession), true);
        app.finishStop?.();
        app.finishRelease?.();
        await app.advance(0);
        app.expect('Connected');
        assert.equal(app.sockets, 2);
        assert.equal(app.destroyed, 1);
        assert.equal(app.ui.retryLogin(app.loginSession), false);
      });
  }
  await check('trust during guard installation retains the original descriptor',
    { pathReadyAt:500, vpn, settings:{killSwitch:true}, delayGuard:true }, async app => {
      await app.advance(600);
      assert.equal(app.ui.retryLogin(app.loginSession), true);
      app.resumeGuard();
      await app.advance(0);
      app.expect('Connected');
      assert.equal(app.sockets,1);
      assert.equal(app.destroyed,0);
      assert.equal(app.starts.length,3);
    });
  for (const action of ['disconnect','removed','kill','revoke']) {
    await check('no login retry after ' + action, { holdFirst:true, vpn }, async app => {
      await app.advance(900);
      assert.ok(app.loginSession);
      if (action === 'disconnect') await app.ui.disconnect();
      else app[action]();
      await app.advance(0);
      assert.equal(app.ui.retryLogin(app.loginSession), false);
      app.resumeProbe();
      await app.advance(6000);
      assert.equal(app.sockets,1);
      assert.equal(app.destroyed,1);
    });
  }
  for (const action of ['disconnect','detach','revoke']) {
    await check(action + ' cancels pending trust retry during failed shutdown', { pathReadyAt:500, vpn, holdStop:true },
      async app => {
        app.expect('Stopping');
        assert.equal(app.ui.retryLogin(app.loginSession), true);
        if (action === 'revoke') app.revoke();
        else await app.ui[action]();
        app.finishStop();
        await app.advance(2000);
        assert.equal(app.sockets,1);
        assert.equal(app.destroyed,1);
      });
  }
  await check('login check timeout cannot prevent teardown', { pathReadyAt:2100, vpn, waitLogin:true }, async app => {
    app.expect('Stopping');
    await app.advance(250);
    app.expect('Failed');
    assert.deepEqual(app.logins, []);
  });
  await check('manual stop never requests a VPN login', { vpn }, async app => {
    app.expect('Connected');
    await app.ui.disconnect();
    await app.advance(250);
    app.expect('Idle');
    assert.ok(!app.commands.includes('vpnNeeds'));
  });
  await check('automatic cold start immediately rejects bypass', { auto: true, address: '10.0.0.2' },
    app => app.expect('Failed'));
  await check('cancelling startup stops automatic retries', { auto: true, pathReadyAt: 2300 }, async app => {
    app.expect('Starting');
    await app.ui.disconnect();
    await app.advance(35000);
    app.expect('Idle');
    assert.equal(app.probes, 2);
  });
  await check('cancel while core starts', { delay: true }, async app => {
    await app.ui.disconnect();
    await app.advance(0);
    app.expect('Stopping');
    assert.equal(app.destroyed, 0);
    app.resume();
    await app.advance(0);
    app.expect('Idle');
  });
  await check('system revocation', {}, async app => { app.revoke(); await app.advance(0); app.expect('Idle'); });
  await check('task removed', {}, async app => {
    app.expect('Connected');
    app.ui.detach();
    app.removed();
    await app.advance(0);
    assert.equal(app.destroyed, 1);
  });
  await check('owner socket closes', {}, async app => {
    app.expect('Connected');
    app.ui.detach();
    app.kill();
    await app.advance(0);
    assert.equal(app.destroyed, 1);
  });
  await check('owner PID disappears', { noSocket: true }, async app => {
    app.expect('Connected');
    app.ui.detach();
    app.alive = false;
    await app.advance(4100);
    assert.equal(app.destroyed, 1);
  });
  await check('settings, inclusion and notifications', {
    settings: { appMode: 'include', apps: ['PRIVATE_APP'], mtu: 1430, notify: true }
  }, async app => {
    app.expect('Connected');
    assert.deepEqual(app.config.trustedApplications, ['PRIVATE_APP', 'test.local']);
    assert.equal(app.config.blockedApplications, undefined);
    assert.equal(app.noticeOpens, 0);
    app.background();
    await app.advance(1800);
    assert.ok(app.notices > 0);
    await app.ui.disconnect();
    await app.advance(0);
    assert.equal(app.noticeClosed, 1);
  });
  await check('verification failure releases the transfer task with the TUN', {
    card: true, settings: { notify: true }, noReply: true
  }, app => {
    app.expect('Failed');
    assert.equal(app.notifying, false);
    assert.equal(app.noticeClosed, 1);
    assert.equal(app.notices, 0);
  });
  await check('application exclusion preserves UI path', {
    settings: { appMode: 'exclude', apps: ['test.local', 'PRIVATE_OTHER'] }
  }, app => {
    app.expect('Connected');
    assert.equal(app.config.trustedApplications, undefined);
    assert.deepEqual(app.config.blockedApplications, ['PRIVATE_OTHER']);
  });
  await check('reject empty inclusion before creating TUN', { settings: { appMode: 'include' } }, app => {
    app.expect('Failed');
    assert.equal(app.sockets, 0);
  });
  await check('capture IPv6 even if disabled', { settings: { ipv6: false }, unreachable6: true }, app => {
    app.expect('Connected');
    assert.equal(app.config.isIPv6Accepted, true);
    assert.equal(app.config.routes.length, 2);
  });
  await check('unexpected IPv6 success when disabled', { settings: { ipv6: false } }, app => app.expect('Failed'));
  await check('connection tests, transfer test and cancel', {}, async app => {
    assert.equal((await app.node('test')).testing, true);
    assert.equal((await app.node('status')).testing, true);
    assert.equal((await app.node('cancel')).testing, false);
    assert.equal((await app.node('speed', 1)).code, 20);
    const plan = { direction: 'both', size: 1 };
    const result = await app.node('speed', 1, JSON.stringify({...plan, unexpected: 'ignored'}));
    assert.deepEqual(app.plan, plan);
    assert.equal(result.testing, true);
    assert.deepEqual(result.uploads, [5432100, 5432101, 5432102]);
    assert.equal(result.other, undefined);
    assert.equal((await app.node('cancel')).testing, false);
    assert.equal((await app.node('network')).code, 20);
    assert.equal((await app.node('select', 17)).code, 20);
  });
  await check('second subscription commands obey the hop revision and independent member count', {hop:true}, async app => {
    assert.equal((await app.node('chainSelect', 5, '122')).code, 26);
    assert.equal((await app.node('chainSelect', 6, '123')).code, 20);
    assert.equal(app.commands.length, 0);
    assert.equal((await app.node('chainTest', -1, '123')).testing,true);
    assert.equal((await app.node('chainCancel', -1, '123')).testing,false);
    const manual = await app.node('chainSelect',5,'123');
    assert.equal(manual.selected,5);
    assert.equal(manual.other, undefined);
    assert.deepEqual(manual.excluded,[4]);
    assert.equal((await app.node('chainStatus', -1, '123')).active,5);
    assert.equal((await app.node('chainSelect',-1,'123')).selected,-1);
    assert.equal(app.saved,'');
    assert.equal((await app.node('status')).selected,0);
  });
  await check('4096-node measurements with reordered events', { count: 4096, reverse: true }, async app => {
    const result = await app.node('status');
    assert.ok(app.resultParts > 1);
    assert.equal(result.delays.length, 4096);
    assert.equal(result.uploads[4095], 5432100 + 4095);
    assert.equal(result.downloads[4095], 123456789 + 4095);
    const plan = { direction: 'download', size: 5, mask: '1'.repeat(4096) };
    assert.equal((await app.node('speed', -1, JSON.stringify(plan))).testing, true);
    assert.deepEqual(app.plan, plan);
    assert.equal((await app.node('cancel')).testing, false);
  });
  await check('select and automatic mode preserve the TUN', {}, async app => {
    assert.equal((await app.node('select', 2)).selected, 2);
    assert.equal(app.saved, 'PRIVATE_NODE2');
    const auto = await app.node('select', -1);
    assert.equal(auto.selected, -1);
    assert.equal(auto.active, 1);
    assert.equal(app.saved, '#hdy-auto#');
    assert.equal(app.sockets, 1);
    assert.equal(app.stopped, 0);
  });
  await check('failed node retains current selection', { selectionFailure: true }, async app => {
    assert.equal((await app.node('select', 2)).code, 21);
    assert.equal(app.selected, 0);
    assert.equal(app.saved, '');
    app.expect('Connected');
  });
  await check('rollback on selection storage error', { storeFailure: true }, async app => {
    assert.equal((await app.node('select', 1)).code, 25);
    assert.deepEqual(app.commands, ['select', 'rollback']);
    assert.equal(app.selected, 0);
    app.expect('Connected');
  });
  await check('stop if rollback also fails', { storeFailure: true, rollbackFailure: true }, async app => {
    await app.node('select', 1);
    await app.advance(0);
    app.expect('Failed');
  });
  await check('late selection cannot overwrite a closed session', { delaySwitch: true }, async app => {
    const changing = app.node('select', 2);
    await app.advance(0);
    assert.equal((await app.node('select', 1)).code, 23);
    await app.ui.disconnect();
    await app.advance(0);
    assert.equal((await changing).code, 22);
    app.resumeSwitch();
    await app.advance(0);
    assert.equal(app.saved, '');
    assert.equal((await app.node('status')).code, 19);
    app.expect('Idle');
  });
  await check('command deadline does not discard a committed switch', { dropReply: true }, async app => {
    const switching = app.node('select', 2);
    await app.advance(15500);
    assert.equal((await switching).code, 24);
    assert.equal(app.saved, 'PRIVATE_NODE2');
    app.expect('Connected');
  });
  await check('Wi-Fi to cellular, transient loss and recovery', {}, async app => {
    app.network(0);
    await app.advance(1000);
    assert.match(app.detail, /等待恢复/);
    app.network(12);
    app.network(13);
    await app.advance(2500);
    assert.deepEqual(app.ui.incidents.rows.map(r => r.message), ['底层网络已恢复', '底层网络已断开']);
    assert.deepEqual(app.commands, ['network']);
    assert.equal(app.probes, 4);
    assert.equal(app.detail, '');
    assert.equal(app.sockets, 1);
    assert.equal(app.stopped, 0);
    app.expect('Connected');
  });
  for (const killSwitch of [true, false]) {
    await check('known offline before background waits for a new network on resume, guard=' + killSwitch,
      { settings: { killSwitch } }, async app => {
        app.offline = true;
        app.network(0);
        await app.advance(2000);
        assert.match(app.detail, /等待恢复/);
        app.background();
        await app.advance(5000);
        app.foreground();
        await app.advance(30000);
        app.ui.recheck();
        await app.advance(30000);
        app.expect('Connected');
        assert.match(app.detail, /等待恢复/);
        assert.equal(app.probes, 2, 'offline is not evidence that the tunnel failed');
        assert.deepEqual(app.ui.incidents.rows.map(r => r.message), ['底层网络已断开']);
        app.offline = false;
        app.network(11);
        await app.advance(3000);
        app.expect('Connected');
        assert.equal(app.detail, '');
        assert.equal(app.probes, 4);
        assert.equal(app.sockets, 1);
        assert.deepEqual(app.ui.incidents.rows.map(r => r.message), ['底层网络已恢复', '底层网络已断开']);
      });
  }
  for (const restored of [true, false]) {
    await check('record offline edges in background without extra probes or handoff reports, restored=' + restored,
      { settings: { killSwitch: true } }, async app => {
        app.background();
        const changes = app.states.length;
        app.network(0);
        await app.advance(2000);
        assert.deepEqual(app.ui.incidents.rows.map(r => r.message), ['底层网络已断开']);
        if (restored) {
          app.network(11);
          await app.advance(2000);
          app.network(12);
          await app.advance(2000);
          assert.deepEqual(app.ui.incidents.rows.map(r => r.message), ['底层网络已恢复', '底层网络已断开']);
        }
        await app.advance(30000);
        assert.equal(app.networkReports, restored ? 2 : 1);
        assert.equal(app.states.length, changes);
        assert.equal(app.probes, 2);
        app.foreground();
        await app.advance(30000);
        if (!restored) {
          assert.equal(app.probes, 2);
          assert.match(app.detail, /等待恢复/);
          app.network(11);
          await app.advance(3000);
        }
        app.expect('Connected');
        assert.equal(app.detail, '');
        assert.equal(app.probes, 4);
        assert.equal(app.sockets, 1);
        assert.deepEqual(app.ui.incidents.rows.map(r => r.message), ['底层网络已恢复', '底层网络已断开']);
      });
  }
  for (const hidden of [true, false]) {
    await check('link recovery during a settings reload clears the offline revision, hidden=' + hidden,
      { delayReload: true }, async app => {
        app.network(0);
        await app.advance(2000);
        if (hidden) app.background();
        app.ui.reload();
        await app.advance(0);
        app.network(11);
        await app.advance(2000);
        app.expect('Reloading');
        assert.equal(app.probes, 2);
        assert.deepEqual(app.ui.incidents.rows.map(r => r.message), ['底层网络已恢复', '底层网络已断开']);
        app.resumeReload();
        await app.advance(2000);
        app.expect('Connected');
        assert.equal(app.probes, 4);
        assert.ok(app.ui.networkRevision() > 0);
        if (hidden) app.foreground();
        else app.ui.recheck();
        await app.advance(2000);
        assert.equal(app.probes, 6);
        assert.equal(app.sockets, 1);
      });
  }
  await check('sustained no-route failures in background recheck the path without a fake handoff', {}, async app => {
    app.background();
    app.counters.failures = 0;
    await app.advance(2000);
    app.counters.lastError = 6;
    app.counters.failures++;
    await app.advance(2000);
    assert.deepEqual(app.pathChecks, []);
    app.counters.failures++;
    await app.advance(2000);
    assert.deepEqual(app.pathChecks, [5]);
    assert.equal(app.detail, '');
    assert.equal(app.stopped, 0);
    assert.equal(app.probes, 2);
    app.expect('Connected');
  });
  await check('suspended UI receives no checks, resumes in place', {}, async app => {
    app.background();
    app.staleQuery();
    app.network(12);
    await app.advance(65000);
    assert.equal(app.probes, 2);
    assert.equal(app.samples.length, 0);
    assert.equal(app.stopped, 0);
    assert.deepEqual(app.commands, ['network']);
    app.foreground();
    await app.advance(2500);
    assert.equal(app.probes, 4);
    app.expect('Connected');
  });
  await check('resume after a frozen owner misses extension death never probes the physical path', {}, async app => {
    app.background();
    await app.advance(9000);
    app.killExtension();
    app.sleepMs = 15 * 60 * 1000;
    app.foreground();
    await app.advance(1000);
    assert.equal(app.probes, 2, 'no HTTPS requests before the replacement TUN');
    assert.equal(app.sockets, 1, 'a single missing PID must not start a replacement');
    await app.advance(6000);
    app.expect('Connected');
    assert.equal(app.probes, 4);
    assert.equal(app.sockets, 2);
    assert.equal(app.extensionStops || 0, 0);
    assert.ok(!app.states.includes('Failed'));
  });
  await check('queued samples do not postpone the two PID checks on resume', {}, async app => {
    app.background();
    app.killExtension();
    app.sleepMs = 12 * 60 * 1000;
    app.staleSample();
    app.foreground();
    await app.advance(500);
    app.staleSample();
    app.staleStatus('Verified');
    app.staleStatus('PeerAck');
    await app.advance(750);
    assert.equal(app.sockets, 1, 'a single missing PID is insufficient');
    assert.equal(app.probes, 2, 'no requests before replacement');
    await app.advance(300);
    app.expect('Connected');
    assert.equal(app.sockets, 2);
    assert.equal(app.probes, 4);
    assert.equal(app.routeChecks, 1);
  });
  await check('resume waits for fresh peer proof despite queued status and an explicit recheck', {}, async app => {
    app.background();
    app.sleepMs = 90000;
    app.losePhase = 'PeerAck';
    app.foreground();
    app.staleSample();
    app.staleStatus('Verified');
    app.ui.recheck();
    await app.advance(9000);
    assert.equal(app.probes, 2);
    await app.advance(2000);
    app.expect('Connected');
    assert.equal(app.probes, 4);
    assert.equal(app.sockets, 1);
  });
  await check('unknown peer after resume cannot launch a probe or a replacement', {}, async app => {
    app.background();
    app.killExtension();
    app.live = '';
    app.sleepMs = 90000;
    app.foreground();
    await app.advance(45000);
    app.expect('Unconfirmed');
    app.staleStatus('Verified');
    await app.advance(2000);
    app.expect('Unconfirmed');
    assert.equal(app.probes, 2);
    assert.equal(app.sockets, 1);
    await app.ui.disconnect();
    await app.advance(5000);
    app.expect('Idle');
  });
  const resumedLive = {};
  await check('resume still rejects a physical response from a live session', resumedLive, async app => {
    app.background();
    app.sleepMs = 90000;
    resumedLive.address = '10.0.0.8';
    app.foreground();
    await app.advance(3000);
    app.expect('Failed');
    assert.match(app.detail, /未通过 VPN/);
    assert.equal(app.sockets, 1);
  });
  await check('recreated UI recovers a verified session during outage', {}, async app => {
    await app.node('select', 2);
    app.ui.detach();
    app.offline = true;
    await app.attach();
    app.expect('Connected');
    assert.match(app.detail, /HTTPS/);
    assert.equal(app.stopped, 0);
    assert.equal((await app.node('status')).selected, 2);
    app.offline = false;
    await app.advance(2600);
    assert.equal(app.detail, '');
    assert.equal(app.sockets, 1);
  });
  const resumed = {};
  await check('recreated UI refuses a bypassing session', resumed, async app => {
    app.ui.detach();
    resumed.address = '10.0.0.8';
    await app.attach();
    app.expect('Failed');
  });
  await check('temporary outage keeps TUN while retrying', {}, async app => {
    app.offline = true;
    app.ui.recheck();
    await app.advance(200);
    assert.match(app.detail, /重试/);
    assert.equal(app.stopped, 0);
    app.offline = false;
    await app.advance(2600);
    assert.equal(app.detail, '');
    assert.deepEqual(app.ui.incidents.rows.map(r => r.message), ['隧道验证恢复正常', '隧道验证未通过，正在重试']);
    app.expect('Connected');
  });
  await check('manual check after foreground recovery exhausted', {}, async app => {
    app.background();
    app.offline = true;
    await app.advance(1000);
    app.foreground();
    await app.advance(20000);
    app.expect('Connected');
    assert.match(app.detail, /HTTPS/);
    assert.deepEqual(app.ui.incidents.rows.map(r => r.message), ['隧道连续验证失败', '隧道验证未通过，正在重试']);
    app.offline = false;
    app.ui.recheck();
    await app.advance(100);
    assert.equal(app.detail, '');
    assert.equal(app.ui.incidents.rows[0].message, '隧道验证恢复正常');
    assert.equal(app.sockets, 1);
  });
  await check('recheck uses the new path even with an older probe in flight', {}, async app => {
    app.holdProbe = true;
    app.ui.recheck();
    await app.advance(10);
    assert.equal(typeof app.resumeProbe, 'function');
    await app.node('select', 2);
    app.ui.recheck();
    await app.advance(10);
    assert.equal(app.probes, 5);
    app.resumeProbe();
    await app.advance(10);
    assert.equal(app.probes, 5);
    assert.equal(app.detail, '');
    app.expect('Connected');
  });
  const policy = {};
  await check('a physical-network response during recovery is fatal', policy, async app => {
    policy.address = '10.0.0.9';
    app.ui.recheck();
    await app.advance(10);
    app.expect('Failed');
  });
  await noticeVisibilityTests();
  await guardTests();
  await reloadTests();
}

async function noticeVisibilityTests() {
  await check('foreground VPN publishes no notice until background, removal still stops the tunnel',
    { settings: { notify: true } }, async app => {
      const session = app.ui.connectedSession();
      app.foreground();
      await app.advance(3200);
      app.expect('Connected');
      assert.equal(app.noticeAtDispatch, false);
      assert.equal(app.noticeOpens, 0);
      assert.equal(app.notices, 0);
      assert.deepEqual(app.samples.at(-1), [120, 190]);
      app.background();
      app.background();
      await app.advance(2200);
      assert.equal(app.noticeOpens, 1);
      assert.equal(app.noticeSession, session);
      assert.equal(app.noticeProxy, false);
      assert.ok(app.notices > 0);
      const samples = app.notices;
      const oldStop = app.noticeStop;
      app.foreground();
      app.foreground();
      await app.advance(2200);
      assert.equal(app.noticeClosed, 1);
      assert.equal(app.notifying, false);
      assert.equal(app.notices, samples);
      oldStop();
      await app.advance(0);
      app.expect('Connected');
      assert.equal(app.ui.connectedSession(), session);
      assert.equal(app.sockets, 1);
      assert.equal(app.destroyed, 0);
      assert.equal(app.stopped, 0);
      app.background();
      await app.advance(0);
      assert.equal(app.noticeOpens, 2);
      app.removed();
      await app.advance(10000);
      app.expect('Idle');
      assert.equal(app.noticeClosed, 2);
      assert.equal(app.sockets, 1);
      assert.equal(app.destroyed, 1);
    });
  await check('switch visibility during initial route verification without aborting the pending VPN',
    { holdFirst: true, settings: { notify: true } }, async app => {
      app.expect('Starting');
      assert.equal(app.noticeOpens, 0);
      app.background();
      await app.advance(0);
      assert.equal(app.noticeOpens, 1);
      assert.equal(app.notifying, true);
      app.foreground();
      await app.advance(0);
      app.expect('Starting');
      assert.equal(app.noticeClosed, 1);
      app.resumeProbe();
      await app.advance(0);
      app.expect('Connected');
      assert.equal(app.notifying, false);
      assert.equal(app.noticeOpens, 1);
      assert.equal(app.sockets, 1);
      assert.equal(app.stopped, 0);
    });
  for (const serviceMode of ['tun', 'proxy']) {
    await check('rapid visibility changes wait for the old notice and publish only once: ' + serviceMode,
      { settings: { serviceMode, notify: true } }, async app => {
        const session = app.ui.connectedSession();
        app.background();
        app.foreground();
        await app.advance(0);
        assert.equal(app.noticeOpens, 0);
        app.background();
        app.foreground();
        app.background();
        await app.advance(0);
        assert.equal(app.noticeOpens, 1);
        const oldStop = app.noticeStop;
        app.holdNoticeClose = true;
        app.foreground();
        app.background();
        app.foreground();
        app.background();
        await app.advance(0);
        assert.equal(app.noticeClosed, 1);
        assert.equal(app.noticeOpens, 1);
        app.holdNoticeClose = false;
        app.releaseNoticeClose();
        await app.advance(0);
        assert.equal(app.noticeOpens, 2);
        assert.equal(app.noticeSession, session);
        assert.equal(app.notifying, true);
        if (serviceMode === 'tun') oldStop();
        await app.advance(0);
        app.expect('Connected');
        assert.equal(app.ui.connectedSession(), session);
        assert.equal(app.starts.length, 1);
        assert.equal(app.stopped, 0);
        await app.ui.disconnect();
        await app.advance(0);
        app.expect('Idle');
        assert.equal(app.noticeClosed, 2);
      });
    await check('visibility never enables a disabled notice: ' + serviceMode,
      { settings: { serviceMode, notify: false } }, async app => {
        app.background();
        await app.advance(2200);
        app.foreground();
        await app.advance(2200);
        app.background();
        await app.advance(2200);
        app.expect('Connected');
        assert.equal(app.noticeOpens, 0);
        assert.equal(app.notices, 0);
        await app.ui.disconnect();
        await app.advance(0);
        app.expect('Idle');
      });
  }
  await check('headless card prepares before dispatch, opening the app retires only the task',
    { card: true, settings: { notify: true } }, async app => {
      const session = app.ui.connectedSession();
      assert.equal(app.noticeAtDispatch, true);
      assert.equal(app.noticeOpens, 1);
      app.foreground();
      await app.advance(2000);
      app.expect('Connected');
      assert.equal(app.noticeClosed, 1);
      assert.equal(app.notifying, false);
      app.background();
      await app.advance(2000);
      assert.equal(app.noticeOpens, 2);
      assert.equal(app.noticeSession, session);
      assert.equal(app.ui.connectedSession(), session);
      assert.equal(app.sockets, 1);
      assert.equal(app.stopped, 0);
    });
}

function expectBlock(app, allowLan = true) {
  app.expect('Blocked');
  assert.equal(app.sockets, 1);
  assert.equal(app.destroyed, 0);
  assert.equal(app.ui.activeRoute(), '');
  assert.ok(app.ui.connectedSession());
  assert.equal(app.starts.at(-1).config, allowLan ? '#hdy-block-lan#' : '#hdy-block#');
  assert.equal(app.starts.at(-1).fd, app.fd);
  assert.notEqual(app.notifying, true);
}

async function guardTests() {
  const protectedSettings = { killSwitch: true, notify: true, cnDirect: true };
  const stopped = { settings: protectedSettings, stats: { stopped: 1 } };
  await check('native packet loop exits in background, block until an explicit retry', stopped, async app => {
    app.expect('Connected');
    app.background();
    await app.advance(800);
    expectBlock(app);
    assert.match(app.detail, /核心已停止/);
    assert.equal(app.starts.length, 2);
    assert.equal(app.samples.length, 0);
    stopped.stats.stopped = 0;
    app.foreground();
    await app.advance(20000);
    expectBlock(app);
    app.ui.reload(true);
    await app.advance(1000);
    app.expect('Connected');
    assert.equal(app.sockets, 1);
    assert.equal(app.starts.length, 3);
    assert.equal(app.probes, 4);
  });
  await check('native packet loop exits without protection, release the TUN', {
    stats: { stopped: 1 }
  }, async app => {
    await app.advance(800);
    app.expect('Failed');
    assert.match(app.detail, /核心已停止/);
    assert.equal(app.destroyed, 1);
  });
  for (const blocked of [false, true]) {
    await check('lost heartbeat invalidates the reported ' + (blocked ? 'block' : 'connection') +
      ' but retains the TUN', { settings: protectedSettings, noReply: blocked }, async app => {
      app.expect(blocked ? 'Blocked' : 'Connected');
      app.dropStatus = true;
      await app.advance(40000);
      app.expect('Unconfirmed');
      assert.match(app.detail, /无响应/);
      assert.equal(app.ui.activeRoute(), '');
      assert.equal(app.ui.connectedSession(), '');
      assert.equal(app.ui.settingsSession(), '');
      assert.equal((await app.node('status')).code, 19);
      assert.deepEqual(app.signals.slice(-2), ['Fault', 'Query']);
      app.ui.reload(true);
      await app.advance(60000);
      app.expect('Unconfirmed');
      assert.equal(app.destroyed, 0);
      assert.equal(app.starts.length, 2);
      assert.ok(!app.signals.includes('Stop'));
      assert.ok(!app.states.includes('Stopping'));
      assert.ok(app.signals.filter(signal => signal === 'Fault').length > 1);
      app.dropStatus = false;
      await app.advance(10000);
      expectBlock(app);
      assert.equal(app.starts.length, 2);
    });
  }
  await check('retry a lost fault after the foreground event channel recovers', {
    settings: protectedSettings
  }, async app => {
    app.dropCommands = app.dropStatus = true;
    await app.advance(40000);
    app.expect('Unconfirmed');
    assert.equal(app.starts.length, 1);
    app.background();
    await app.advance(0);
    const count = app.signals.length;
    await app.advance(60000);
    assert.equal(app.signals.length, count);
    app.dropCommands = app.dropStatus = false;
    app.foreground();
    await app.advance(0);
    expectBlock(app);
    assert.ok(!app.signals.includes('Stop'));
  });
  await check('explicit stop remains available when no status can be confirmed', {
    settings: protectedSettings
  }, async app => {
    app.dropCommands = app.dropStatus = true;
    await app.advance(65000);
    app.expect('Unconfirmed');
    assert.equal(app.destroyed, 0);
    assert.ok(!app.signals.includes('Stop'));
    await app.ui.disconnect();
    await app.advance(4000);
    app.expect('Idle');
    assert.equal(app.signals.at(-1), 'Stop');
    assert.equal(app.destroyed, 1);
  });
  await check('a lost status channel cannot tear down a healthy VPN', {}, async app => {
    app.dropStatus = true;
    await app.advance(45000);
    app.expect('Unconfirmed');
    assert.equal(app.destroyed, 0);
    assert.ok(!app.signals.includes('Fault'));
    assert.ok(!app.signals.includes('Stop'));
    app.staleSample();
    app.expect('Unconfirmed');
    app.dropStatus = false;
    await app.advance(10000);
    app.expect('Connected');
    assert.equal(app.sockets, 1);
    assert.equal(app.probes, 4);
  });
  await check('confirmed extension loss after a status outage still recovers', {}, async app => {
    app.dropStatus = true;
    await app.advance(45000);
    app.expect('Unconfirmed');
    const old = app.requested.session;
    app.killExtension();
    app.dropStatus = false;
    await app.advance(7500);
    app.expect('Connected');
    assert.notEqual(app.requested.session, old);
    assert.equal(app.probes, 4);
    assert.equal(app.sockets, 2);
    assert.equal(app.extensionStops || 0, 0);
    app.killExtension();
    await app.advance(16000);
    app.expect('Connected');
    assert.equal(app.sockets, 3);
  });
  for (const action of ['disconnect', 'remove', 'revoke', 'guard']) {
    await check('no recovery from unconfirmed status after ' + action,
      { settings: { killSwitch: action === 'guard' } }, async app => {
        app.dropStatus = true;
        await app.advance(45000);
        app.expect('Unconfirmed');
        // Observe one absence, then interrupt the 1.3 s confirmation window.
        if (action === 'revoke') app.gone = true;
        else app.killExtension();
        await app.advance(4900);
        if (action === 'disconnect') await app.ui.disconnect();
        if (action === 'remove') {
          app.removed();
          app.ui.detach();
        }
        if (action === 'revoke') {
          app.revoke();
          await app.advance(0);
          assert.equal(app.live, '');
        }
        app.dropStatus = false;
        await app.advance(50000);
        assert.equal(app.sockets, 1);
        assert.equal(app.states.filter(s => s === 'Starting').length, 1);
        if (action === 'guard') app.expect('Unconfirmed');
        if (action === 'disconnect') app.expect('Idle');
      });
  }
  for (const stale of [false, true]) {
    await check('recover automatic member only for same revision, stale=' + stale,
      {auto:true, profileRevision:1200, stats:{autoMember:2,autoCountry:0x4a50},settings:{preferSameRegion:true}}, async app => {
        await app.advance(2100);
        app.revision = stale ? 1201 : 1200;
        app.killExtension();
        app.lostPeer();
        await app.advance(8500);
        app.expect('Connected');
        assert.equal(app.requested.autoMember,2);
        assert.equal(app.requested.autoCountry,0x4a50);
        assert.equal(app.requested.profileRevision,1200);
        assert.equal(app.resumeIndex,stale ? -1 : 1);
      });
  }
  for (const card of [false, true]) {
    await check('bounded immediate, 5 s and 15 s recovery after double confirmation, card=' + card,
      {card, settings: {notify: true}}, async app => {
        for (const [i, delay] of [0, 5000, 15000].entries()) {
          const old = app.requested.session;
          app.killExtension();
          app.lostPeer();
          await app.advance(1300 + delay - 1);
          assert.equal(app.dispatches, i + 1);
          if (delay) app.expect('Starting');
          await app.advance(100);
          app.expect('Connected');
          assert.notEqual(app.requested.session, old);
          assert.equal(app.sockets, i + 2);
          assert.equal(app.probes, (i + 2) * 2);
          assert.equal(app.notifying, card);
          assert.equal(app.extensionStops || 0, 0);
        }
        app.killExtension();
        await app.advance(50000);
        app.expect('Failed');
        assert.match(app.detail, /再次退出/);
        assert.equal(app.sockets, 4);
        assert.equal(app.dispatches, 4);
        assert.equal(app.notifying, false);
      });
  }
  for (const action of ['disconnect', 'remove', 'revoke', 'missing', 'replacement', 'mode', 'late-stop']) {
    await check('cancel pending recovery after ' + action, { card: true, settings: { notify: true } }, async app => {
      app.killExtension();
      app.lostPeer();
      await app.advance(1500);
      app.killExtension();
      app.lostPeer();
      await app.advance(1800);
      app.expect('Starting');
      assert.equal(app.notifying, false);
      if (action === 'disconnect') await app.ui.disconnect();
      if (action === 'remove') app.removed();
      if (action === 'revoke') app.staleStatus('Closing');
      if (action === 'missing') app.live = '';
      if (action === 'replacement') app.gone = false;
      if (action === 'mode') app.settings.serviceMode = 'proxy';
      if (action === 'late-stop') {
        app.holdInspection = true;
        await app.advance(5000);
        await app.ui.disconnect();
        app.continueInspection();
      }
      await app.advance(30000);
      app.expect('Idle');
      assert.equal(app.dispatches, 2);
      assert.equal(app.extensionStops || 0, 0);
    });
  }
  for (const action of ['another-vpn', 'unavailable', 'brief-overlap', 'stop', 'remove']) {
    await check('check system routes before resuming after ' + action, {}, async app => {
      app.killExtension();
      app.otherVpn = action === 'another-vpn' || action === 'brief-overlap';
      app.routeUnavailable = action === 'unavailable';
      app.holdRoute = action === 'stop' || action === 'remove';
      app.lostPeer();
      await app.advance(1400);
      assert.equal(app.dispatches, 1);
      if (action === 'brief-overlap') app.otherVpn = false;
      if (action === 'stop') await app.ui.disconnect();
      if (action === 'remove') app.removed();
      app.continueRoute?.();
      await app.advance(6000);
      app.expect(action === 'brief-overlap' ? 'Connected' : (app.holdRoute ? 'Idle' : 'Failed'));
      assert.equal(app.dispatches, action === 'brief-overlap' ? 2 : 1);
      assert.equal(app.extensionStops || 0, 0);
    });
  }
  await check('socket close, foreground resume and periodic inspection share one confirmation', {}, async app => {
    app.background();
    await app.advance(4100);
    const before = app.inspections;
    app.killExtension();
    app.lostPeer();
    app.foreground();
    await app.advance(1100);
    assert.equal(app.inspections, before + 1);
    assert.equal(app.dispatches, 1);
    await app.advance(500);
    assert.equal(app.inspections, before + 3, 'two checks plus baseline for replacement');
    assert.equal(app.dispatches, 2);
    app.expect('Connected');
  });
  await check('late owner socket close cannot override a confirmed pending retry', {}, async app => {
    app.killExtension();
    app.lostPeer();
    await app.advance(1500);
    app.background();
    app.killExtension();
    app.foreground();
    await app.advance(1500);
    app.expect('Starting');
    app.lostPeer();
    await app.advance(5500);
    app.expect('Connected');
    assert.equal(app.dispatches, 3);
    assert.equal(app.extensionStops || 0, 0);
  });
  await check('rearm recovery only after five verified minutes, then rate limit the next loss', {
    card:true, settings:{notify:true}
  }, async app => {
    app.killExtension();
    app.lostPeer();
    await app.advance(1500);
    app.expect('Connected');
    await app.advance(5 * 60 * 1000 + 4500); // Next live-PID sample after the stability window.
    app.killExtension();
    app.lostPeer();
    await app.advance(1500);
    app.expect('Connected');
    assert.equal(app.sockets, 3);
    assert.equal(app.probes, 6);
    assert.equal(app.ui.incidents.rows.filter(r => r.message.includes('验证通过')).length, 2);
    app.killExtension();
    app.lostPeer();
    await app.advance(2000);
    app.expect('Starting');
    await app.advance(5000);
    app.expect('Connected');
    assert.equal(app.sockets, 4);
    assert.equal(app.notifying, true);
  });
  await check('delayed discovery cannot turn a short-lived recovery into five healthy minutes', {}, async app => {
    app.background();
    app.killExtension();
    app.lostPeer();
    await app.advance(299000);
    app.expect('Connected');
    assert.equal(app.sockets, 2);
    app.killExtension();
    app.sleepMs = 30 * 60 * 1000;
    app.foreground();
    await app.advance(4000);
    app.expect('Starting');
    assert.equal(app.probes, 4);
    assert.equal(app.sockets, 2);
    await app.advance(3000);
    app.expect('Connected');
    assert.equal(app.sockets, 3);
  });
  await check('a failed replacement cannot restart itself after the stability window', {auto:true}, async app => {
    app.killExtension();
    app.offline = true;
    await app.advance(6 * 60 * 1000);
    app.expect('Failed');
    assert.match(app.detail, /连接验证超时/);
    assert.equal(app.sockets, 2);
    assert.equal(app.ui.incidents.rows.filter(r => r.message.includes('验证通过')).length, 0);
  });
  await check('an unconfirmed replacement does not replenish the recovery budget', {}, async app => {
    app.killExtension();
    await app.advance(7500);
    app.expect('Connected');
    app.dropStatus = true;
    await app.advance(6 * 60 * 1000);
    app.expect('Unconfirmed');
    app.killExtension();
    app.dropStatus = false;
    await app.advance(6100);
    assert.equal(app.sockets, 2);
    await app.advance(5000);
    app.expect('Connected');
    assert.equal(app.sockets, 3);
  });
  await check('disconnect wins the foreground PID confirmation race after rearming', {}, async app => {
    app.background();
    app.killExtension();
    await app.advance(6 * 60 * 1000);
    app.expect('Connected');
    app.killExtension();
    app.sleepMs = 30 * 60 * 1000;
    app.foreground();
    await app.advance(500);
    await app.ui.disconnect();
    await app.advance(45000);
    app.expect('Idle');
    assert.equal(app.sockets, 2);
    assert.equal(app.probes, 4);
  });
  for (const lag of [500, 2100, 3900, 4300, 4501, 6200]) {
    await check('process list lags socket closure by ' + lag + 'ms', {card:true}, async app => {
      app.killExtension();
      app.gone = false;
      app.lostPeer();
      await app.advance(lag);
      app.gone = true;
      await app.advance(12000);
      app.expect('Connected');
      assert.equal(app.sockets, 2);
      assert.equal(app.probes, 4);
      assert.equal(app.extensionStops || 0, 0);
      assert.match(app.ui.incidents.rows[0].message, /重连.*验证通过/);
    });
  }
  for (const late of ['first', 'second']) {
    await check('socket timeout yields to a late ' + late + ' PID observation', { card: true }, async app => {
      app.killExtension();
      app.holdInspection = late === 'first';
      app.lostPeer();
      await app.advance(1000);
      app.holdInspection = true;
      await app.advance(late === 'first' ? 5000 : 6100);
      app.holdInspection = false;
      app.continueInspection();
      await app.advance(3000);
      app.expect('Connected');
      assert.equal(app.sockets, 2);
      assert.equal(app.extensionStops || 0, 0);
      assert.ok(!app.states.includes('Failed'));
    });
  }
  for (const action of ['disconnect', 'remove', 'timeout']) {
    await check('bounded final PID check respects ' + action, { card: true }, async app => {
      app.killExtension();
      app.gone = false;
      app.lostPeer();
      await app.advance(6000);
      app.gone = true;
      app.holdInspection = true;
      await app.advance(800);
      assert.equal(app.dispatches, 1);
      assert.ok(!app.states.includes('Stopping'));
      if (action === 'disconnect') await app.ui.disconnect();
      if (action === 'remove') {
        app.removed();
        app.ui.detach();
      }
      if (action === 'timeout') {
        await app.advance(6000);
        app.expect('Failed');
        assert.match(app.detail, /扩展连接已中断/);
      }
      app.holdInspection = false;
      app.continueInspection();
      await app.advance(30000);
      assert.equal(app.dispatches, 1);
      if (action === 'disconnect') app.expect('Idle');
      if (action === 'remove') assert.equal(app.extensionStops || 0, 0);
    });
  }
  await check('explicit disconnect during death confirmation wins', {}, async app => {
    app.killExtension();
    await app.advance(4900);
    await app.ui.disconnect();
    await app.advance(50000);
    app.expect('Idle');
    assert.equal(app.sockets, 1);
  });
  await check('single missing PID cannot trigger a new tunnel', {}, async app => {
    app.dropStatus = true;
    app.gone = true;
    await app.advance(4800);
    app.gone = app.dropStatus = false;
    await app.advance(10000);
    app.expect('Connected');
    assert.equal(app.sockets, 1);
  });
  for (const reason of ['deny', 'createFailure']) {
    await check('no protection before the system grants a TUN: ' + reason,
      { settings: protectedSettings, [reason]: true }, app => {
        app.expect('Failed');
        if (reason === 'createFailure') assert.match(app.detail, /已有 VPN 连接/);
        assert.ok(!app.states.includes('Blocked'));
        assert.equal(app.sockets, 0);
        assert.equal(app.starts.length, 0);
      });
  }
  const missing = { missing: true, settings: { ...protectedSettings,
    appMode: 'include', apps: ['PRIVATE_APP'], killSwitchAllowLan: false } };
  await check('capture selected apps before reading the profile, retry on the same TUN', missing, async app => {
    expectBlock(app, false);
    assert.deepEqual(app.config.trustedApplications, ['PRIVATE_APP', 'test.local']);
    assert.equal(app.starts.length, 1);
    assert.equal(app.probes, 0);
    assert.equal((await app.node('status')).code, 19);
    assert.equal(app.notices, 0);
    const id = app.ui.connectedSession();
    missing.missing = false;
    app.ui.reload(true);
    await app.advance(0);
    app.expect('Connected');
    assert.equal(app.ui.connectedSession(), id);
    assert.equal(app.sockets, 1);
    assert.equal(app.stopped, 1);
    assert.equal(app.starts[1].fd, app.starts[0].fd);
    assert.equal(app.starts[1].config.cnDirect, false);
    assert.equal(app.settings.cnDirect, true);
    assert.equal(app.noticeOpens, 0);
    app.background();
    await app.advance(0);
    assert.equal(app.notifying, true);
    assert.equal(app.probes, 2);
  });
  const invalid = { error: 14, settings: { ...protectedSettings, appMode: 'exclude', apps: ['PRIVATE_OTHER'] } };
  await check('startup error blocks until retry or explicit disconnect', invalid, async app => {
    expectBlock(app);
    assert.deepEqual(app.config.blockedApplications, ['PRIVATE_OTHER']);
    assert.equal(app.stopped, 1);
    assert.equal(app.starts[0].fd, app.starts[1].fd);
    app.background();
    app.network(12);
    app.updatedRules();
    await app.advance(65000);
    app.foreground();
    await app.advance(46000);
    expectBlock(app);
    assert.equal(app.probes, 0);
    assert.equal(app.starts.length, 2);
    app.ui.detach();
    await app.attach();
    expectBlock(app);
    app.ui.reload();
    await app.advance(0);
    expectBlock(app);
    assert.equal(app.starts.length, 4);
    await app.ui.disconnect();
    await app.advance(0);
    app.expect('Idle');
    assert.equal(app.destroyed, 1);
  });
  await check('guard startup failure still retains the captured descriptor', {
    settings: protectedSettings, noReply: true, guardError: 15
  }, async app => {
    expectBlock(app);
    assert.match(app.detail, /局域网/);
    await app.advance(60000);
    expectBlock(app);
    assert.equal(app.starts.length, 2);
  });
  await check('automatic startup timeout under protection installs the guard', {
    settings: protectedSettings, auto: true, pathReadyAt: 40000
  }, async app => {
    app.expect('Starting');
    await app.advance(31000);
    expectBlock(app);
    const probes = app.probes;
    await app.advance(30000);
    assert.equal(app.probes, probes);
    expectBlock(app);
  });
  await check('transient recheck failures recover, four consecutive failures block traffic', {
    settings: protectedSettings
  }, async app => {
    app.offline = true;
    app.ui.recheck();
    await app.advance(3000);
    app.expect('Connected');
    assert.match(app.detail, /重试/);
    app.offline = false;
    await app.advance(5000);
    assert.equal(app.detail, '');
    assert.equal(app.starts.length, 1);
    const probes = app.probes;
    app.offline = true;
    app.ui.recheck();
    await app.advance(17499);
    app.expect('Connected');
    assert.equal(app.probes - probes, 6);
    await app.advance(1);
    expectBlock(app);
    assert.equal(app.probes - probes, 8);
    assert.equal(app.ui.incidents.rows[0].message, '隧道连续验证失败');
  });
  const bypass = { settings: protectedSettings };
  await check('unexpected IPv6 bypass replaces the proxy, never the system routes', bypass, async app => {
    app.expect('Connected');
    assert.equal(app.noticeOpens, 0);
    bypass.address6 = '2001:db8::1';
    app.ui.recheck();
    await app.advance(0);
    expectBlock(app);
    bypass.address6 = undefined;
    app.ui.reload();
    await app.advance(0);
    app.expect('Connected');
    assert.equal(app.sockets, 1);
    assert.equal(app.noticeOpens, 0);
    assert.equal(app.starts.length, 3);
  });
  for (const action of ['removed', 'kill', 'revoke']) {
    await check('guard releases on ' + action + ' but not ordinary backgrounding', {
      settings: protectedSettings, noReply: true
    }, async app => {
      app.background();
      await app.advance(600000);
      expectBlock(app);
      app.ui.detach();
      app[action]();
      await app.advance(5000);
      assert.equal(app.destroyed, 1);
      assert.equal(app.starts.length, 2);
    });
  }
  await check('owner removal during guard installation waits for native completion', {
    settings: protectedSettings, error: 14, delayGuard: true
  }, async app => {
    assert.equal(typeof app.resumeGuard, 'function');
    app.ui.detach();
    app.removed();
    await app.advance(100);
    assert.equal(app.destroyed, 0);
    app.resumeGuard();
    await app.advance(0);
    assert.equal(app.destroyed, 1);
    assert.equal(app.starts.length, 2);
  });
  await check('a recreated UI can stop a pending guard without waiting for its timeout', {
    settings: protectedSettings, error: 14, delayGuard: true
  }, async app => {
    app.ui.detach();
    await app.attach();
    app.expect('Starting');
    await app.ui.disconnect();
    await app.advance(0);
    app.expect('Stopping');
    app.resumeGuard();
    await app.advance(0);
    app.expect('Idle');
    assert.equal(app.destroyed, 1);
  });
  await check('changing subscription in protected mode retains the session and descriptor', {
    settings: protectedSettings
  }, async app => {
    const session = app.ui.connectedSession();
    app.content = 'PRIVATE_CHANGED';
    app.ui.restart(session);
    await app.advance(0);
    app.expect('Connected');
    assert.equal(app.ui.connectedSession(), session);
    assert.equal(app.sockets, 1);
    assert.equal(app.starts.at(-1).body, app.content);
    assert.equal(app.starts.length, 2);
    assert.equal(app.reloads.length, 0);
    assert.equal(app.probes, 4);
  });
}

async function reloadTests() {
  for (const stopped of [1, 0]) {
    await check('late core sample cannot stop or duplicate sampling after reload ' + stopped,
      { holdStats: true }, async app => {
        await app.advance(1000);
        assert.equal(app.statsCount, 1);
        app.settings.dns = 'quad9';
        app.ui.reload();
        await app.advance(0);
        app.expect('Connected');
        assert.equal(app.reloads.length, 1);
        app.resumeStats(stopped);
        await app.advance(0);
        app.expect('Connected');
        assert.equal(app.samples.length, 0);
        await app.advance(3100);
        assert.equal(app.statsCount, 3);
        assert.equal(app.samples.length, 2);
        assert.equal(app.stopped, 0);
      });
  }
  await check('the visible notification can stop an in-flight reload', {settings:{notify:true}}, async app => {
    app.background();
    await app.advance(0);
    assert.equal(app.notifying, true);
    app.holdProbe = true;
    app.ui.reload();
    await app.advance(0);
    app.expect('Reloading');
    app.noticeStop();
    await app.advance(0);
    app.expect('Idle');
    assert.equal(app.notifying, false);
    app.resumeProbe();
    await app.advance(0);
    app.expect('Idle');
  });
  for (const hold of [true, false]) {
    await check('a lost status signal respects the notification hold setting: ' + hold, {
      settings:{notify:true, killSwitch:true, killSwitchHold:hold}
    }, async app => {
      app.dropCommands = app.dropStatus = true;
      await app.advance(40000);
      app.expect('Unconfirmed');
      assert.equal(app.noticeOpens, 0);
      app.background();
      await app.advance(0);
      assert.equal(app.notifying, true);
      app.dropCommands = app.dropStatus = false;
      assert.equal(app.noticeHold, hold);
      app.noticeStop();
      if (hold) {
        app.expect('Unconfirmed');
        await app.ui.disconnect();
      }
      await app.advance(0);
      app.expect('Idle');
    });
  }
  await check('policy reload stays private, rechecks the new route and retains counters', {}, async app => {
    const session = app.ui.connectedSession();
    await app.advance(1000);
    assert.deepEqual(app.samples.at(-1), [120, 190]);
    app.settings.dns = 'quad9';
    app.settings.notify = true;
    app.settings.rules[0].name = 'PRIVATE_UPDATED';
    app.key = Buffer.alloc(32, 73).toString('base64');
    app.holdProbe = true;
    app.ui.reload();
    await app.advance(0);
    app.expect('Reloading');
    assert.equal(app.ui.activeRoute(), '');
    assert.equal((await app.node('test')).code, 19);
    assert.equal(app.noticeOpens, 0);
    app.resumeProbe();
    await app.advance(0);
    app.expect('Connected');
    assert.equal(app.noticeOpens, 0);
    assert.equal(app.ui.connectedSession(), session);
    assert.equal(app.ui.activeRoute(), app.key);
    assert.equal(app.probes, 4);
    assert.equal(app.reloads[0].dns, 'quad9');
    assert.equal(app.reloads[0].rules[0].name, 'PRIVATE_UPDATED');
    app.background();
    await app.advance(0);
    assert.equal(app.notifying, true);
    app.settings.notify = false;
    app.ui.reload();
    await app.advance(1000);
    assert.equal(app.notifying, false);
    assert.equal(app.noticeClosed, 1);
    assert.deepEqual(app.samples.at(-1), [120, 190]);
    assert.deepEqual(app.commands, ['reload', 'reload']);
    assert.equal(app.starts.length, 1);
    assert.equal(app.stopped, 0);
    assert.equal(app.sockets, 1);
  });
  await check('reload code 30 rebuilds Go with the saved node on the original descriptor', {
    reloadCode: 30
  }, async app => {
    await app.node('select', 2);
    await app.advance(1000);
    app.settings.tlsPadding = true;
    app.ui.reload();
    await app.advance(1000);
    app.expect('Connected');
    assert.equal(app.reloads.length, 1);
    assert.equal(app.starts.length, 2);
    assert.equal(app.starts[1].fd, app.starts[0].fd);
    assert.equal(app.starts[1].node, 'PRIVATE_NODE2');
    assert.equal(app.starts[1].config.tlsPadding, true);
    assert.equal(app.stopped, 1);
    assert.equal(app.sockets, 1);
    assert.equal(app.destroyed, 0);
    assert.deepEqual(app.samples.at(-1), [240, 380]);
    assert.equal(app.probes, 4);
  });
  await check('explicit system MTU and app scope rebuild replaces the TUN once', {
    settings: { killSwitch: true }
  }, async app => {
    const session = app.ui.connectedSession();
    Object.assign(app.settings, { mtu: 1390, appMode: 'exclude', apps: ['PRIVATE_APP'] });
    app.ui.restart(session, true);
    await app.advance(0);
    app.expect('Connected');
    assert.notEqual(app.ui.connectedSession(), session);
    assert.equal(app.destroyed, 1);
    assert.equal(app.sockets, 2);
    assert.equal(app.config.mtu, 1390);
    assert.deepEqual(app.config.blockedApplications, ['PRIVATE_APP']);
    assert.notEqual(app.starts[0].fd, app.starts[1].fd);
  });
  await check('turning protection on and off changes the active route but preserves preferences', {
    settings: { cnDirect: true }
  }, async app => {
    for (const enabled of [true, false]) {
      app.settings.killSwitch = enabled;
      app.ui.reload();
      await app.advance(0);
      app.expect('Connected');
      assert.equal(app.reloads.at(-1).cnDirect, !enabled);
      assert.equal(app.settings.cnDirect, true);
    }
    app.offline = true;
    app.ui.reload();
    await app.advance(0);
    app.expect('Failed');
    assert.equal(app.starts.length, 1);
    assert.equal(app.destroyed, 1);
  });
  for (const failure of [{ reloadCode: 14 }, { reloadThrows: true }, { noReply: true }]) {
    const opts = {};
    await check('enabling protection captures reload failure: ' + Object.keys(failure)[0],
      opts, async app => {
        Object.assign(opts, failure);
        app.settings.killSwitch = true;
        app.settings.killSwitchAllowLan = false;
        app.ui.reload();
        await app.advance(0);
        expectBlock(app, false);
        assert.equal(app.reloads.length, 1);
        assert.equal(app.starts.length, 2);
      });
  }
  const delayed = { delayReload: true };
  await check('consecutive saves coalesce into one reload of the latest settings', delayed, async app => {
    const session = app.ui.settingsSession();
    assert.ok(session);
    app.settings.dns = 'google';
    app.ui.reload();
    await app.advance(0);
    app.expect('Reloading');
    assert.equal(app.ui.settingsSession(), session);
    for (const dns of ['quad9', 'dnspod', 'alidns']) {
      app.settings.dns = dns;
      app.ui.reload();
    }
    await app.advance(0);
    assert.equal(app.reloads.length, 1);
    delayed.delayReload = false;
    app.resumeReload();
    await app.advance(0);
    app.expect('Connected');
    assert.deepEqual(app.reloads.map(config => config.dns), ['google', 'alidns']);
    assert.equal(app.ui.settingsSession(), session);
    assert.equal(app.starts.length, 1);
    assert.equal(app.probes, 6);
  });
  await check('queued subscription replacement takes precedence over later policy edits', {
    delayReload: true, settings: { killSwitch: true }
  }, async app => {
    app.ui.reload();
    await app.advance(0);
    app.content = 'PRIVATE_CHANGED';
    app.ui.reload(true);
    app.settings.fakeDns = true;
    app.ui.reload();
    app.resumeReload();
    await app.advance(0);
    app.expect('Connected');
    assert.equal(app.reloads.length, 1);
    assert.equal(app.starts.length, 2);
    assert.equal(app.starts[1].config.fakeDns, true);
    assert.equal(app.starts[1].body, app.content);
    assert.equal(app.sockets, 1);
  });
  for (const action of ['disconnect', 'removed', 'revoke']) {
    await check('cancel in-flight reload and queued fallback on ' + action, {
      delayReload: true, reloadCode: 30, settings: { killSwitch: true }
    }, async app => {
      app.ui.reload();
      await app.advance(0);
      app.expect('Reloading');
      app.ui.reload(true);
      if (action === 'disconnect') await app.ui.disconnect();
      else app[action]();
      await app.advance(0);
      app.expect('Stopping');
      assert.equal(app.ui.settingsSession(), '');
      assert.equal(app.destroyed, 0);
      app.resumeReload();
      await app.advance(60000);
      app.expect('Idle');
      assert.equal(app.starts.length, 1);
      assert.equal(app.reloads.length, 1);
      assert.equal(app.probes, 2);
      assert.equal(app.destroyed, 1);
    });
  }
  await check('system rule update triggers a reload and coalesces changes while starting', {
    delay: true
  }, async app => {
    app.expect('Starting');
    app.updatedRules();
    app.updatedRules();
    await app.advance(0);
    assert.equal(app.reloads.length, 0);
    app.resume();
    await app.advance(0);
    app.expect('Connected');
    assert.equal(app.reloads.length, 1);
    app.updatedRules();
    await app.advance(0);
    app.expect('Connected');
    assert.equal(app.reloads.length, 2);
    assert.equal(app.probes, 6);
    assert.equal(app.sockets, 1);
  });
  const concurrent = { delayReload: true, settings: { killSwitch: true } };
  await check('a background rule update cannot discard a queued subscription replacement', concurrent, async app => {
    app.ui.reload();
    await app.advance(0);
    app.updatedRules();
    app.content = 'PRIVATE_CHANGED';
    app.ui.restart(app.ui.settingsSession());
    concurrent.delayReload = false;
    await app.advance(0);
    app.resumeReload();
    await app.advance(0);
    app.expect('Connected');
    assert.equal(app.starts.length, 2);
    assert.equal(app.starts.at(-1).body, app.content);
    assert.equal(app.sockets, 1);
  });
  await check('reattaching the UI during reload still requires fresh route proof', {
    delayReload: true, settings: { killSwitch: true }
  }, async app => {
    app.ui.reload();
    await app.advance(0);
    app.ui.detach();
    await app.attach();
    app.expect('Reloading');
    app.offline = true;
    app.resumeReload();
    await app.advance(0);
    expectBlock(app);
    assert.equal(app.probes, 4);
  });
  for (const lost of ['Query', 'Reloading']) {
    await check('a lost discovery ' + lost + ' during reload still requires new tunnel proof', {
      delayReload:true, settings:{killSwitch:true}
    }, async app => {
      app.ui.reload();
      await app.advance(0);
      app.ui.detach();
      app.losePhase = lost;
      await app.attach();
      assert.equal(app.losePhase, '');
      app.offline = true;
      app.resumeReload();
      await app.advance(2500);
      expectBlock(app);
      assert.equal(app.probes, 4);
      assert.equal(app.sockets, 1);
    });
  }
  for (const detach of [false, true]) {
    const app = simulation({});
    await app.attach();
    if (detach) app.ui.detach();
    await app.advance(60000);
    assert.equal(app.signals.filter(item => item === 'Query').length, detach ? 1 : 3);
    if (!detach) app.ui.detach();
    console.log('PASS', detach ? 'detach cancels discovery retries' : 'idle discovery retries are bounded');
  }
  for (const reattach of [false, true]) {
    await check('a timeout cannot release protection during ' + (reattach ? 'reattachment' : 'activation'), {
      delayReload: true, settings: { killSwitch: reattach }
    }, async app => {
      app.settings.killSwitch = true;
      app.ui.reload();
      await app.advance(0);
      if (reattach) {
        app.ui.detach();
        await app.attach();
      }
      app.expect('Reloading');
      // Hold the command across the 30 s deadline and, after reattachment,
      // another four heartbeat periods. The TUN must survive both.
      await app.advance(reattach ? 75000 : 30500);
      assert.equal(app.destroyed, 0);
      assert.ok(!app.states.includes('Stopping'));
      app.resumeReload();
      await app.advance(0);
      expectBlock(app);
    });
  }
}

// A pending Promise with only virtual timers does not keep Node alive.
process.once('beforeExit', () => {
  if (pendingTest && !process.exitCode) {
    console.error('UNRESOLVED', pendingTest);
    process.exitCode = 1;
  }
});
main().catch(error => { console.error(error); process.exitCode = 1; });
