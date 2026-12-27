const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const root = path.join(__dirname, '../entry/src/main');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const formName = JSON.parse(read('resources/base/profile/switch_form.json')).forms[0].name;
const source = name => read('ets/switchform/' + name + '.ets');
const AUTO_NODE = '#hdy-auto#';
const VpnState = {Idle:0, Starting:1, Connected:2, Stopping:3, Failed:4, Reloading:5, Blocked:6, Unconfirmed:7};
const tick = () => new Promise(resolve => setImmediate(resolve));
function deferred() {
  let resolve, reject;
  const promise = new Promise((ok, fail) => { resolve = ok; reject = fail; });
  return {promise, resolve, reject};
}

// Compile the actual ArkTS logic once. Each test gets an independent singleton
// and in-memory substitutes for the OS, private stores, clock and VPN process.
function compile(src) {
  const code = ts.transpileModule(src, { compilerOptions: { target: ts.ScriptTarget.ES2021,
    module: ts.ModuleKind.CommonJS } }).outputText;
  return new Function('exports', 'require', 'Date', 'postCardAction', 'AppStorage', code);
}
const card = source('SwitchCard');
const modules = {
  SystemActions: compile(source('SystemActions')),
  SwitchFormAbility: compile(source('SwitchFormAbility')),
  SwitchCards: compile(source('SwitchCards')),
  DesktopSession: compile(source('DesktopSession')),
  SwitchCard: compile('export class Card { ' +
    card.slice(card.indexOf('  private pending()'), card.indexOf('  @Builder')) + ' }'),
  EntryAbility: compile(read('ets/entryability/EntryAbility.ets'))
};
function fixture() {
  const f = {
    now: 42000, moves: 0, attaches: 0, detaches: 0, lookups: 0, calls: [], posts: [], updates: [], polls: [],
    forms: [{formName, formId:'15', dimension:2}], tickets: new Map([['15', randomUUID()]]),
    config: {serviceMode:'vpn', chainStatus:'off'}, profiles: [{id:'first', selected:'A', nodes:['A','B']}],
    context: {getApplicationContext: () => ({filesDir:'/private', setColorMode() {}}),
      moveAbilityToBackground: async () => { f.moves++; }},
    exits: 0,
    last: () => f.updates.at(-1)
  };
  class Controller {
    constructor(change, stats) { this.change = change; this.stats = stats; }
    async attach() { f.attaches++; await f.attachWait; }
    detach() { f.detaches++; }
    connectedSession() { return this.session; }
    async nodeCommand(...args) { f.polls.push(args); return f.result; }
    emit(state, session = 'active') {
      this.session = state === VpnState.Connected ? session : '';
      this.change(state, 'detail');
    }
    async connect() { f.calls.push('connect'); this.emit(VpnState.Starting); }
    async disconnect() { f.calls.push('disconnect'); this.emit(VpnState.Stopping); }
  }
  const fileId = file => file.match(/^\/private\/hdy-switch-(\d+)$/)?.[1];
  const api = {
    '@kit.AbilityKit': {UIAbility: class {}, ConfigurationConstant:{ColorMode:{COLOR_MODE_NOT_SET:0}},
      AbilityConstant:{REASON_MESSAGE_DESKTOP_SHORTCUT:'shortcut'},
      wantConstant:{Params:{LAUNCH_REASON_MESSAGE:'ohos.params.launchReasonMessage'}}},
    '@kit.PerformanceAnalysisKit': {hilog:{info() {}, warn() {}}},
    '@kit.ArkTS': {util:{generateRandomUUID:randomUUID}},
    '@kit.CoreFileKit': {fileIo:{
      readTextSync: file => f.tickets.get(fileId(file)),
      OpenMode: {WRITE_ONLY:1, CREATE:2, TRUNC:4},
      openSync: file => ({fd:fileId(file)}),
      writeSync: (id, value) => { f.tickets.set(id, value); return value.length; },
      unlinkSync: file => f.tickets.delete(fileId(file)),
      closeSync() {}
    }},
    '@kit.FormKit': {
      FormExtensionAbility: class {},
      formInfo: {FormParam:{IDENTITY_KEY:'formId', DIMENSION_KEY:'dimension'}},
      formBindingData: {createFormBindingData: value => value},
      formProvider: {
        getPublishedRunningFormInfos: async () => { f.lookups++; return f.forms; },
        updateForm: async (id, binding) => {
          assert.equal(binding.instance, id);
          await f.updateWait;
          f.updates.push(binding);
        }
      }
    },
    '../profiles/ProfileStore': {AUTO_NODE, ProfileStore: class { async list() { return f.profiles; } }},
    '../settings/SettingsStore': {loadSettings: async () => f.config},
    '../vpn/VpnController': {VpnController: Controller, VpnState},
    '../profiles/ProfileInputs': {receiveProfileWant() {}},
    '../vpn/VpnChannel': {stopVpnOnExit() { f.exits++; }}
  };
  const storage = new Map();
  storage.setOrCreate = storage.set;
  for (const [name, run] of Object.entries(modules)) {
    const exports = {};
    run(exports, id => api[id], {now:() => f.now}, (_, params) => f.posts.push(params), storage);
    api['../switchform/' + name] = exports;
    api['./' + name] = exports;
    if (name === 'EntryAbility') f.EntryAbility = exports.default;
    else if (name === 'SwitchFormAbility') f.SwitchFormAbility = exports.default;
    else Object.assign(f, exports);
  }
  f.session = f.desktopSession;
  f.controller = f.session.controller;
  return f;
}

async function desktopRegistration() {
  const app = JSON.parse(read('module.json5')).module;
  const owner = app.abilities.find(item => item.name === 'EntryAbility');
  assert.equal(owner.launchType, 'singleton');
  assert.deepEqual(owner.backgroundModes, ['dataTransfer']);
  assert.ok(app.requestPermissions.some(item => item.name === 'ohos.permission.KEEP_BACKGROUND_RUNNING'));
  const ext = app.extensionAbilities.find(item => item.name === 'SwitchFormAbility');
  assert.equal(ext.type, 'form');
  const form = JSON.parse(read('resources/base/profile/switch_form.json')).forms[0];
  assert.deepEqual(form.supportDimensions.slice().sort(), ['1*2','2*2','2*4']);
  assert.equal(form.isDynamic, true);
  assert.doesNotMatch(card, /ToggleType\.Switch/);
  assert.match(card, /sys\.symbol\.power/);
  for (const mode of ['base', 'dark']) {
    const palette = JSON.parse(read('resources/' + mode + '/element/switch_card_color.json')).color;
    for (const [,color] of card.matchAll(/app\.color\.(hdy_card_\w+)/g)) {
      assert.ok(palette.some(item => item.name === color), mode + ' ' + color);
    }
  }
  const f = fixture();
  const ability = Object.assign(new f.SwitchFormAbility(), {context:f.context});
  const bind = (id, dimension) => ability.onAddForm({parameters:{formId:id, dimension}});
  const square = bind('15', 2);
  assert.equal(square.ticket, f.tickets.get('15'));
  const wide = bind('28', 3);
  assert.equal(wide.formDimension, 3);
  assert.equal(wide.instance, '28');
  assert.ok(wide.ticket && wide.ticket !== square.ticket);
  const args = JSON.stringify({hdyCard:'28', hdyTicket:wide.ticket, hdyOp:'connect'});
  assert.equal(f.cardCommand(f.context, args), 'connect');
  ability.onUpdateForm('28');
  await tick();
  assert.equal(f.updates.at(-1).ticket, wide.ticket);
  assert.equal(f.updates.at(-1).formDimension, undefined, 'ticket refresh must not reset a wide form');
  ability.onRemoveForm('28');
  assert.equal(f.cardCommand(f.context, args), '');
  assert.notEqual(bind('28', 3).ticket, wide.ticket);
  assert.deepEqual(bind('../15', 2), {});
}

async function backgroundCall() {
  const f = fixture(), listeners = new Map();
  const ability = Object.assign(new f.EntryAbility(), {context:f.context, callee:{
    on:(method, fn) => listeners.set(method, fn), off:method => listeners.delete(method)
  }});
  ability.onCreate({}, {});
  ability.onBackground();
  assert.doesNotThrow(() => listeners.get('hdySwitch')({readString() { throw new Error('bad RPC'); }}));
  const call = (ticket, op) => listeners.get('hdySwitch')({
    readString: () => JSON.stringify({hdyCard:'15', hdyTicket:ticket, hdyOp:op})
  });
  call('invalid', 'connect');
  await tick();
  assert.equal(f.attaches, 0);
  const reply = call(f.tickets.get('15'), 'connect');
  assert.equal(typeof reply.marshalling, 'function');
  await tick();
  assert.deepEqual(f.calls, ['connect']);
  f.controller.emit(VpnState.Connected);
  ability.onNewWant({parameters:{hdyAction:'disconnect'}}, {});
  assert.equal(f.takeSystemAction(), undefined);
  ability.onNewWant({parameters:{hdyAction:'disconnect'}}, {launchReasonMessage:'shortcut'});
  ability.onForeground();
  assert.equal(f.takeSystemAction().op, 'disconnect');
  f.controller.emit(VpnState.Idle);
  assert.equal(f.moves, 1);
  ability.onBackground();
  ability.onNewWant({parameters:{hdyAction:'connect'}}, {launchReasonMessage:'shortcut'});
  assert.equal(f.takeSystemAction().op, 'connect');
  ability.onNewWant({}, {});
  ability.onForeground();
  f.controller.emit(VpnState.Connected);
  assert.equal(f.moves, 1, 'Opening the app cancels a pending return to the launcher');
  assert.equal(f.exits, 0);
  ability.onDestroy();
  assert.equal(f.exits, 1);
  assert.equal(f.detaches, 1);
  assert.equal(listeners.size, 0);
}

async function commands() {
  const f = fixture();
  const button = Object.assign(new f.Card(), {instance:'15', ticket:f.tickets.get('15'), state:'off'});
  button.change();
  const request = f.posts.pop();
  assert.equal(request.action, 'call');
  assert.equal(request.abilityName, 'EntryAbility');
  assert.equal(request.params.method, 'hdySwitch');
  const parse = args => f.cardCommand(f.context, JSON.stringify(args));
  assert.equal(parse(request.params), 'connect');
  for (const invalid of [{hdyOp:'toggle'}, {hdyOp:undefined}, {hdyCard:'../15'}, {hdyCard:15},
    {hdyTicket:randomUUID()}, {hdyCard:'25'}, {extra:'x'.repeat(2049)}]) {
    assert.equal(parse({...request.params, ...invalid}), '');
  }
  for (const raw of ['', 'null', '{', '[]']) assert.equal(f.cardCommand(f.context, raw), '');
  for (const state of ['on', 'blocked', 'unconfirmed']) {
    button.state = state;
    button.change();
    assert.equal(parse(f.posts.pop().params), 'disconnect');
  }
  for (const state of ['starting', 'stopping']) { button.state = state; button.change(); }
  assert.equal(f.posts.length, 0);
  f.tickets.clear();
  assert.equal(parse(request.params), '');
  Object.assign(button, {ticket:'', state:'off'}).change();
  assert.deepEqual(f.posts.pop(), {action:'router', abilityName:'EntryAbility'});
}

async function coldStart() {
  const f = fixture(), s = f.session, c = f.controller;
  await s.call('connect');
  s.init(f.context);
  await s.call('toggle');
  assert.equal(f.attaches, 0);
  const gate = deferred();
  f.attachWait = gate.promise;
  const first = s.call('connect');
  const second = s.call('connect');
  gate.resolve();
  await Promise.all([first, second, tick()]);
  assert.deepEqual(f.calls, ['connect']);
  assert.equal(f.last().state, 'starting');
  await s.call('disconnect');
  c.emit(VpnState.Connected);
  await s.call('connect');
  assert.deepEqual(f.calls, ['connect']);
  const changes = [], stats = [];
  s.onChange = (...event) => changes.push(event);
  s.onStats = (...sample) => stats.push(sample);
  await s.attach(f.context);
  assert.deepEqual(changes.at(-1), [VpnState.Connected, 'detail']);
  assert.equal(f.attaches, 1);
  assert.equal(s.controller, c);
  c.stats(1, 2);
  s.unbind();
  c.stats(3, 4);
  assert.deepEqual(stats, [[1,2]]);
  assert.equal(f.detaches, 0);
  await s.call('disconnect');
  await s.call('disconnect');
  c.emit(VpnState.Idle);
  await s.call('disconnect');
  assert.deepEqual(f.calls, ['connect','disconnect']);
  s.destroy();
  assert.equal(f.detaches, 1);
}

async function restrictions() {
  const f = fixture(), s = f.session, c = f.controller;
  s.init(f.context);
  const main = f.profiles[0];
  f.config = {serviceMode:'proxy', chainStatus:'before', chainProfileId:'hop'};
  for (const profiles of [[], [{...main, needsLogin:true}], [main, {id:'hop', needsLogin:true}]]) {
    f.profiles = profiles;
    await s.call('connect');
    await tick();
    assert.equal(f.last().state, 'error');
  }
  f.config.chainStatus = 'off';
  s.beforeCard = async () => false;
  await s.call('connect');
  assert.deepEqual(f.calls, []);
  s.beforeCard = async () => true;
  await s.call('connect');
  assert.equal(c.proxyMode(), true);
  c.emit(VpnState.Connected);
  f.config.killSwitch = true;
  await s.call('disconnect');
  await tick();
  assert.equal(f.last().state, 'blocked');
  assert.deepEqual(f.calls, ['connect']);
  f.config.killSwitchHold = false;
  await s.call('disconnect');
  c.emit(VpnState.Idle);
  await s.call('connect');
  assert.equal(c.proxyMode(), false);
  assert.deepEqual(f.calls, ['connect','disconnect','connect']);
}

async function publishing() {
  const f = fixture(), cards = new f.SwitchCards();
  f.forms.push({formName, formId:'16', dimension:1}, {formName:'Other', formId:'99'}, {formName, formId:'17'});
  for (const id of ['16','99']) f.tickets.set(id, randomUUID());
  const publish = (state, force = false) => cards.update(f.context,
    {state, node:'A', proxy:false, up:'—', down:'—'}, force);
  const gate = deferred();
  f.updateWait = gate.promise;
  publish('starting');
  await tick();
  publish('on');
  publish('off');
  gate.resolve();
  await tick();
  assert.deepEqual(f.updates.map(item => [item.instance, item.state, item.formDimension]),
    [['15','starting',2], ['15','off',2], ['16','off',1]]);
  assert.equal(f.last().ticket, f.tickets.get('16'));
  f.tickets.delete('16');
  publish('on');
  await tick();
  assert.equal(f.last().instance, '15');
  assert.equal(f.lookups, 1);
  f.now += 12001;
  publish('on');
  await tick();
  assert.equal(f.lookups, 2);
  publish('off', true);
  await tick();
  assert.equal(f.lookups, 3);
}

async function traffic() {
  const f = fixture(), s = f.session, c = f.controller;
  assert.deepEqual([-1, 1023, 1024, 1048576].map(f.cardRate), ['0 B/s','1023 B/s','1.0 KB/s','1.0 MB/s']);
  for (const name of ['https://example.invalid/node','user:pass@host','node?token=private','tag&PASSWORD=p']) {
    assert.equal(f.cardLabel(name), '');
  }
  assert.equal(f.cardLabel('  A\u202eB\n '), 'A B');
  assert.equal(f.cardLabel('x'.repeat(150)).length, 128);
  s.init(f.context);
  const profile = {...f.profiles[0], selected:AUTO_NODE};
  s.setProfile(profile, false);
  c.emit(VpnState.Connected);
  const gate = deferred();
  f.result = gate.promise;
  c.onTraffic(10, 20);
  f.now += 2000;
  c.onTraffic(20, 40);
  assert.deepEqual(f.polls, [['status',-1]]);
  c.emit(VpnState.Connected, 'replacement');
  gate.resolve(JSON.stringify({code:0, active:1}));
  await tick();
  assert.equal(f.last().node, '');
  f.now += 2000;
  f.result = JSON.stringify({code:0, distributed:true, active:0, recent:1});
  c.onTraffic(10 + 4096, 20 + 4194304);
  await tick();
  assert.equal(f.last().node, 'B');
  assert.equal(f.last().up, '1.0 KB/s');
  assert.equal(f.last().down, '1.0 MB/s');
  const stale = deferred();
  f.result = stale.promise;
  f.now += 4000;
  c.onTraffic(0, 0);
  s.setProfile({...profile, nodes:['C','D']}, false, 'C');
  stale.resolve(JSON.stringify({code:0, active:1}));
  await tick();
  assert.equal(f.last().node, 'C');
  assert.equal(f.last().down, '0 B/s');
  s.foreground(true);
  f.now += 4000;
  c.onTraffic(100, 100);
  assert.equal(f.polls.length, 3);
  c.emit(VpnState.Idle);
  await tick();
  assert.deepEqual([f.last().node, f.last().up, f.last().down], ['', '—','—']);
}

async function shortcuts() {
  const f = fixture(), s = f.session, c = f.controller;
  s.init(f.context);
  s.shortcut('connect');
  s.foreground(true);
  c.emit(VpnState.Starting);
  assert.equal(f.moves, 0);
  c.emit(VpnState.Connected);
  c.emit(VpnState.Connected);
  assert.equal(f.moves, 1);
  s.foreground(false);
  s.shortcut('toggle');
  s.foreground(true);
  c.emit(VpnState.Stopping);
  c.emit(VpnState.Idle);
  assert.equal(f.moves, 2);
  for (const cancel of [() => s.cancelReturn(), () => s.foreground(false), () => { f.now += 15001; },
    () => c.emit(VpnState.Failed), () => c.emit(VpnState.Blocked), () => c.emit(VpnState.Unconfirmed)]) {
    s.foreground(false);
    s.shortcut('toggle');
    s.foreground(true);
    cancel();
    s.foreground(true);
    c.emit(VpnState.Connected);
    c.emit(VpnState.Idle);
  }
  s.shortcut('connect');
  c.emit(VpnState.Connected);
  assert.equal(f.moves, 2);
  s.foreground(false);
  s.shortcut('connect');
  s.foreground(true);
  assert.equal(f.moves, 3, 'a repeated connect returns without starting another tunnel');
  c.emit(VpnState.Idle);
  s.foreground(false);
  s.shortcut('disconnect');
  s.foreground(true);
  assert.equal(f.moves, 4, 'disconnect while idle also returns');
}

async function foregroundNode() {
  const f = fixture(), s = f.session, gate = deferred();
  const profile = {...f.profiles[0], selected:AUTO_NODE};
  s.init(f.context);
  s.setProfile(profile, false);
  f.controller.emit(VpnState.Connected);
  f.result = gate.promise;
  f.controller.onTraffic(1, 2);
  assert.equal(f.polls.length, 1);
  s.foreground(true);
  s.setProfile(profile, false, 'B');
  gate.resolve(JSON.stringify({code:0, active:0}));
  await tick();
  assert.equal(f.last().node, 'B');
}

async function cancellation() {
  const f = fixture(), s = f.session;
  s.init(f.context);
  const gate = deferred(), profiles = f.profiles;
  f.profiles = gate.promise;
  const old = s.call('connect');
  await tick();
  s.destroy();
  gate.resolve(profiles);
  await old;
  assert.deepEqual(f.calls, []);
  s.init(f.context);
  f.profiles = profiles;
  await s.call('connect');
  assert.deepEqual(f.calls, ['connect']);
  assert.equal(f.attaches, 2);
}

async function resetRates() {
  const f = fixture(), s = f.session;
  s.init(f.context);
  s.setProfile(f.profiles[0], true);
  f.controller.emit(VpnState.Connected);
  f.controller.onTraffic(0, 0);
  f.now += 4000;
  f.controller.onTraffic(4096, 8192);
  await tick();
  assert.equal(f.last().up, '1.0 KB/s');
  s.destroy();
  s.init(f.context);
  await tick();
  const {state, proxy, node, up, down} = f.last();
  assert.deepEqual([state, proxy, node, up, down], ['off',false,'','—','—']);
}

async function replaceSession() {
  const f = fixture(), s = f.session;
  s.init(f.context);
  const gate = deferred(), profiles = f.profiles;
  f.profiles = gate.promise;
  const old = s.call('connect');
  await tick();
  s.destroy();
  f.profiles = profiles;
  s.init(f.context);
  await s.call('connect');
  gate.reject(new Error('retired profile store'));
  await old;
  await tick();
  assert.deepEqual(f.calls, ['connect']);
  assert.equal(f.last().state, 'starting');
}

async function replaceAttachment() {
  const f = fixture(), s = f.session, gate = deferred();
  s.init(f.context);
  f.attachWait = gate.promise;
  const previous = s.call('connect');
  await tick();
  s.destroy();
  f.attachWait = undefined;
  s.init(f.context);
  await s.call('connect');
  gate.reject(new Error('retired ability'));
  await previous;
  await s.attach(f.context);
  await tick();
  assert.equal(f.attaches, 2);
  assert.deepEqual(f.calls, ['connect']);
  assert.equal(f.last().state, 'starting');
}

async function replaceLookup(fail) {
  const f = fixture(), cards = new f.SwitchCards();
  const gate = deferred(), forms = f.forms;
  f.forms = gate.promise;
  const status = {state:'starting', node:'A', proxy:false, up:'—', down:'—'};
  cards.update(f.context, status);
  await tick();
  f.forms = forms;
  cards.update(f.context, {...status, state:'off'}, true);
  if (fail) gate.reject({code:1});
  else gate.resolve([]);
  await tick();
  assert.equal(f.last()?.state, 'off');
}

async function failedLookup() { await replaceLookup(true); }
async function staleLookup() { await replaceLookup(false); }

(async () => {
  for (const run of [desktopRegistration, commands, backgroundCall, coldStart, restrictions, publishing, traffic, shortcuts,
    cancellation, resetRates, replaceSession, replaceAttachment, failedLookup, staleLookup, foregroundNode]) {
    try {
      await run();
      console.log('PASS desktop session', run.name);
    } catch (err) {
      console.error('FAIL desktop session', run.name, err);
      process.exitCode = 1;
    }
  }
})().catch(err => { console.error(err); process.exitCode = 1; });
