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
  return new Function('exports', 'require', 'Date', 'postCardAction', 'AppStorage', 'setTimeout', 'clearTimeout', code);
}
const card = source('SwitchCard');
const editor = source('HdyCardEditor');
const modules = {
  ProfileQuota: compile(read('ets/profiles/ProfileQuota.ets')),
  Journal: compile(read('ets/profiles/Journal.ets')),
  SystemActions: compile(source('SystemActions')),
  CardPreferences: compile(source('CardPreferences')),
  SwitchFormAbility: compile(source('SwitchFormAbility')),
  SwitchCards: compile(source('SwitchCards')),
  DesktopSession: compile(source('DesktopSession')),
  CardEditor: compile(editor.slice(0, editor.indexOf('@Component')) + 'export class Editor { ' +
    editor.slice(editor.indexOf('  private change('), editor.indexOf('  private move(')) + ' }'),
  SwitchCard: compile('export class Card { ' +
    card.slice(card.indexOf('  private pending()'), card.indexOf('  @Builder')) + ' }'),
  EntryAbility: compile(read('ets/entryability/EntryAbility.ets'))
};
function fixture() {
  const f = {
    now: 42000, moves: 0, attaches: 0, detaches: 0, lookups: 0, calls: [], posts: [], updates: [], polls: [],
    forms: [{formName, formId:'15', dimension:2}], tickets: new Map([['15', randomUUID()]]),
    config: {serviceMode:'vpn', chainStatus:'off'}, profiles: [{id:'first', selected:'A', nodes:['A','B']}],
    context: {applicationInfo:{name:'org.example.vpn'}, getApplicationContext: () => ({filesDir:'/private', setColorMode() {}}),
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
    visibility(value) { f.visibility = value; }
    async connect(fromCard) { f.fromCard = fromCard; f.calls.push('connect'); this.emit(VpnState.Starting); }
    async disconnect() { f.calls.push('disconnect'); this.emit(VpnState.Stopping); }
  }
  const fileId = file => file.match(/^\/private\/hdy-switch-(\d+)$/)?.[1];
  const options = f.options = new Map();
  const timers = f.timers = new Map();
  let seq = 0;
  const schedule = (callback, ms) => {
    timers.set(++seq, {callback, ms});
    return seq;
  };
  f.retry = async () => {
    assert.equal(timers.size, 1, 'exactly one delayed retry');
    const [id, {callback, ms}] = timers.entries().next().value;
    assert.ok(ms > 0 && ms <= 5000);
    timers.delete(id);
    f.now += ms;
    callback();
    await tick();
  };
  const api = {
    '@kit.AbilityKit': {UIAbility: class {},
      appManager:{getRunningProcessInformation:async () => f.processes ?? []}, ConfigurationConstant:{ColorMode:{COLOR_MODE_NOT_SET:0}},
      AbilityConstant:{REASON_MESSAGE_DESKTOP_SHORTCUT:'shortcut'},
      wantConstant:{Params:{LAUNCH_REASON_MESSAGE:'ohos.params.launchReasonMessage'}}},
    '@kit.PerformanceAnalysisKit': {hilog:{info() {}, warn() {}}},
    '@kit.LocalizationKit': {i18n:{System:{getSystemLanguage: () => f.locale || 'zh-Hans'}}},
    '@kit.ArkTS': {util:{generateRandomUUID:randomUUID}},
    '@kit.CoreFileKit': {fileIo:{
      readTextSync: file => {
        if (fileId(file)) return f.tickets.get(fileId(file));
        if (f.optionError) throw {code:f.optionError};
        if (!options.has(file)) throw {code:13900002};
        return options.get(file);
      },
      OpenMode: {WRITE_ONLY:1, CREATE:2, TRUNC:4},
      openSync: file => ({fd:fileId(file) ?? file}),
      writeSync: (id, value) => { (id.startsWith('/') ? options : f.tickets).set(id, value); return value.length; },
      renameSync: (before, after) => { options.set(after, options.get(before)); options.delete(before); },
      unlinkSync: file => fileId(file) ? f.tickets.delete(fileId(file)) : options.delete(file),
      closeSync() {}
    }},
    '@kit.FormKit': {
      FormExtensionAbility: class {},
      formInfo: {FormParam:{IDENTITY_KEY:'formId', DIMENSION_KEY:'dimension'}},
      formBindingData: {createFormBindingData: value => value},
      formProvider: {
        getPublishedRunningFormInfos: async () => {
          f.lookups++;
          if (f.lookupError) throw {code:1};
          return f.forms;
        },
        updateForm: async (id, binding) => {
          assert.equal(binding.instance, id);
          await f.updateWait;
          if (id === f.failForm) throw {code:2};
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
  const storage = f.storage = new Map();
  storage.setOrCreate = storage.set;
  for (const [name, run] of Object.entries(modules)) {
    const exports = {};
    run(exports, id => api[id], class extends Date { static now() { return f.now; } }, (_, params) => f.posts.push(params), storage,
      schedule, id => timers.delete(id));
    api['../switchform/' + name] = exports;
    if (name === 'ProfileQuota') api['../profiles/ProfileQuota'] = exports;
    if (name === 'Journal') api['../profiles/Journal'] = exports;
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
  f.processes = [{processName:'org.example.vpn:form'}];
  ability.onUpdateForm('28');
  await tick();
  assert.equal(f.updates.at(-1).state,'off', 'a restored card cannot retain a cached active tunnel without an owner');
  for (const processName of ['org.example.vpn','org.example.vpn:vpn']) {
    f.processes = [{processName:'org.example.vpn:form'}, {processName}];
    ability.onUpdateForm('28');
    await tick();
    assert.equal(f.updates.at(-1).state,undefined, 'a form update never overwrites the live controller');
  }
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
  call(f.tickets.get('15'), 'disconnect');
  await tick();
  assert.deepEqual(f.calls, ['connect','disconnect']);
  f.controller.emit(VpnState.Idle);
  assert.equal(f.storage.get('hdyVisible'), false);
  assert.equal(f.moves, 0);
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
  for (const state of ['starting', 'stopping']) {
    button.state = state;
    button.change();
    assert.equal(parse(f.posts.pop().params), 'refresh');
  }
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
  assert.equal(f.visibility, false);
  assert.deepEqual(f.fromCard, {notify:false,killSwitch:false,hold:false});
  await s.call('refresh');
  await tick();
  assert.equal(f.last().state, 'starting');
  s.foreground(true);
  assert.equal(f.visibility, true);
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

async function cardStartupPolicy() {
  for (const [notify,killSwitch,killSwitchHold,hold] of [
    [true,true,undefined,true], [true,true,false,false], [false,false,true,false], [true,false,true,false]
  ]) {
    const f = fixture();
    f.session.init(f.context);
    Object.assign(f.config, {notify,killSwitch,killSwitchHold});
    await f.session.call('connect');
    assert.deepEqual(f.fromCard, {notify,killSwitch,hold});
    f.session.destroy();
  }
}

async function staleSpinner() {
  const f = fixture(), s = f.session, c = f.controller;
  s.init(f.context);
  await s.call('refresh');
  await tick();
  assert.equal(f.last().state, 'off');
  assert.deepEqual(f.calls, []);
  c.emit(VpnState.Connected);
  f.config = undefined;
  await s.call('disconnect');
  await tick();
  assert.equal(f.last().state, 'on', 'a preflight error cannot mark a live connection as failed');
  assert.deepEqual(f.calls, []);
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

async function terminalDelivery() {
  for (const [busy, final, fault] of [
    ['starting', 'on', 'lookup'], ['stopping', 'off', 'empty'], ['starting', 'error', 'update'],
    ['stopping', 'blocked', 'partial'], ['starting', 'unconfirmed', 'ticket']
  ]) {
    const f = fixture(), cards = new f.SwitchCards();
    f.forms.push({formName, formId:'16', dimension:3});
    f.tickets.set('16', randomUUID());
    const forms = f.forms;
    const publish = state => cards.update(f.context, {state, node:'A', proxy:false, up:'—', down:'—'}, true);
    publish(busy);
    await tick();
    assert.equal(f.updates.length, 2);
    if (fault === 'lookup') f.lookupError = true;
    if (fault === 'empty') f.forms = [];
    if (fault === 'partial') f.forms = [forms[0]];
    if (fault === 'update') f.failForm = '16';
    if (fault === 'ticket') f.tickets.delete('16');
    publish(final);
    await tick();
    const ticket = randomUUID();
    f.tickets.set('16', ticket);
    f.saveCardPreferences(f.context, '16', ticket, {buttons:[], details:false, hideNode:true});
    f.forms = forms;
    f.lookupError = false;
    f.failForm = undefined;
    await f.retry();
    assert.deepEqual(f.updates.map(u => [u.instance, u.state]),
      [['15', busy], ['16', busy], ['15', final], ['16', final]], fault);
    assert.equal(f.last().ticket, ticket);
    assert.equal(f.last().node, '');
    assert.equal(f.timers.size, 0);
  }
}

async function disclosureDelivery() {
  for (const fault of ['lookup', 'empty', 'update', 'inFlight', 'busy', 'removed']) {
    const f = fixture(), s = f.session, id = '15', ticket = f.tickets.get(id), forms = f.forms;
    forms.push({formName, formId:'16', dimension:3});
    f.tickets.set('16', randomUUID());
    f.saveCardPreferences(f.context, id, ticket, {buttons:[], details:true, hideNode:false});
    s.init(f.context);
    s.setProfile(f.profiles[0], false, '', {profile:'Trial', usage:'3 GB', enabled:[]});
    if (fault === 'busy') f.controller.emit(VpnState.Starting);
    await tick();
    const fields = row => [row.node, row.profile, row.usage];
    assert.deepEqual(fields(f.updates.findLast(row => row.instance === id)), ['A', 'Trial', '3 GB']);
    const view = Object.assign(new f.Editor(), {items:forms, selected:0, ticket, context:() => f.context});
    const gate = deferred();
    if (fault === 'inFlight') {
      f.updateWait = gate.promise;
      s.setProfile({...f.profiles[0], selected:'B'}, false, '', {profile:'Trial', usage:'3 GB', enabled:[]});
      await tick();
    }
    if (fault === 'lookup' || fault === 'inFlight') f.lookupError = true;
    if (fault === 'empty' || fault === 'removed') f.forms = [];
    if (fault === 'update' || fault === 'busy') f.failForm = id;
    view.change([], false, true);
    gate.resolve();
    await tick();
    if (fault === 'removed') {
      for (let n = 0; n < 3; n++) await f.retry();
      assert.equal(f.timers.size, 0);
      continue;
    }
    const before = f.updates.length;
    f.lookupError = false;
    f.failForm = undefined;
    f.forms = forms;
    await f.retry();
    assert.deepEqual(f.updates.slice(before).map(row => row.instance), [id], fault);
    assert.deepEqual(fields(f.last()), ['', '', ''], fault);
    assert.equal(f.timers.size, 0);
  }
}

async function deliveryBudget() {
  const f = fixture(), cards = new f.SwitchCards(), forms = f.forms;
  const publish = state => cards.update(f.context, {state, node:'A', proxy:false, up:'—', down:'—'}, true);
  f.forms = [];
  publish('starting');
  await tick();
  publish('on');
  await tick();
  assert.equal(f.timers.size, 0, 'never retry on devices without cards');
  f.forms = forms;
  publish('starting');
  await tick();
  f.failForm = '15';
  publish('on');
  await tick();
  assert.equal(f.timers.size, 1);
  f.failForm = undefined;
  publish('stopping');
  await tick();
  assert.equal(f.timers.size, 0, 'new state retires an old retry');
  f.forms = [];
  publish('off');
  await tick();
  for (let n = 0; n < 3 && f.timers.size; n++) await f.retry();
  assert.equal(f.timers.size, 0, 'removed card must not keep polling');
  assert.deepEqual(f.updates.map(u => u.state), ['starting', 'stopping']);
  publish('off');
  await tick();
  assert.equal(f.timers.size, 0, 'later samples do not resurrect an exhausted retry');

  // A new operation also supersedes a retry whose form lookup is already in flight.
  f.forms = forms;
  publish('starting');
  await tick();
  f.lookupError = true;
  publish('error');
  await tick();
  const gate = deferred();
  f.lookupError = false;
  f.forms = gate.promise;
  await f.retry();
  f.forms = forms;
  publish('off');
  gate.resolve(forms);
  await tick();
  assert.deepEqual(f.updates.map(u => u.state), ['starting', 'stopping', 'starting', 'off']);
  assert.equal(f.timers.size, 0);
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
  assert.deepEqual(f.polls, [['cardStatus',-1]]);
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

async function shortcutStaysForeground() {
  const {Idle, Starting, Connected, Stopping, Failed, Blocked, Unconfirmed} = VpnState;
  for (const [op, initial, ...states] of [
    ['connect', Idle, Starting, Connected], ['disconnect', Connected, Stopping, Idle],
    ['toggle', Idle, Starting, Connected], ['toggle', Connected, Stopping, Idle],
    ['connect', Connected], ['disconnect', Idle],
    ['connect', Idle, Starting, Failed], ['connect', Idle, Starting, Blocked],
    ['connect', Idle, Starting, Unconfirmed]
  ]) {
    for (const cold of [true, false]) {
      const f = fixture();
      const ability = Object.assign(new f.EntryAbility(), {context:f.context, callee:{on() {}, off() {}}});
      const want = {parameters:{hdyAction:op}};
      const shortcut = {launchReasonMessage:'shortcut'};
      if (cold) {
        ability.onCreate(want, shortcut);
        f.controller.emit(initial);
      } else {
        ability.onCreate({}, {});
        ability.onBackground();
        f.controller.emit(initial);
        ability.onNewWant(want, {});
        assert.equal(f.takeSystemAction(), undefined, 'an untrusted Want cannot run a shortcut');
        ability.onNewWant(want, shortcut);
      }
      ability.onForeground();
      assert.equal(f.takeSystemAction()?.op, op);
      assert.equal(f.takeSystemAction(), undefined, 'each shortcut is dispatched once');
      assert.deepEqual(f.calls, [], 'only the foreground page executes the queued action');
      for (const state of states) f.controller.emit(state);
      await tick();
      assert.equal(f.moves, 0, op + ' must leave the application in the foreground');
      assert.equal(f.storage.get('hdyVisible'), true);
      ability.onDestroy();
    }
  }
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

async function independentCardViews() {
  const f = fixture(), cards = new f.SwitchCards();
  const context = f.context;
  const ticket = f.tickets.get('15');
  const button = Object.assign(new f.Card(), {instance:'15', ticket, state:'on'});
  for (const key of [...f.CARD_ACTIONS, 'customize', 'profiles', 'update', 'nodes']) {
    button.view(key);
    const post = f.posts.pop();
    assert.equal(post.action, 'router');
    assert.equal(f.cardCommand(context,JSON.stringify(post.params)), '');
    assert.ok(f.receiveSystemAction(context, {parameters: {formId:'15', params:JSON.stringify(post.params)}}, {}));
    const request = f.takeSystemAction();
    assert.deepEqual([request.op,request.view,request.card],['cardView',key,'15']);
    assert.equal(f.takeSystemAction(), undefined);
  }
  assert.deepEqual(f.calls, []);
  for (const hdyView of ['', 'toggle', 'disconnect', 'invalid', true]) {
    const params = JSON.stringify({hdyCard:'15', hdyTicket:ticket, hdyView});
    assert.equal(f.receiveSystemAction(context, {parameters:{params}}, {}),false);
    assert.equal(f.takeSystemAction(), undefined);
  }
  f.forms.push({formName, formId:'22', dimension:3});
  f.tickets.set('22',randomUUID());
  const prefs = {buttons:['mode','apps','ipv6','apps','invalid','kill'], details:true, hideNode:true};
  f.saveCardPreferences(context,'15', ticket,prefs);
  const full = f.readCardPreferences(context,'15',ticket);
  assert.deepEqual(full.buttons,['mode','apps','ipv6','kill']);
  assert.deepEqual(f.displayedButtons(full.buttons, 1),['mode']);
  assert.equal(f.displayedButtons(f.CARD_ACTIONS, 3).length,7);
  assert.throws(() => f.saveCardPreferences(context,'22', ticket,prefs));
  const status = {state:'on', node:'Example', up:'1 KB/s', down:'2 KB/s', proxy:false, extras:{
    profile:'Local example', usage:'2 GB', ping:'23 ms', remote:true, feedback:'ok', enabled:['ipv6']}};
  cards.update(context,status,true);
  await tick();
  const [a,b] = f.updates;
  assert.deepEqual(a.buttons,['mode','apps','ipv6']);
  assert.deepEqual(a.captions,['VPN','应用','IPv6']);
  assert.deepEqual(a.enabled,['ipv6']);
  assert.deepEqual(b.enabled,[]);
  assert.deepEqual([a.node,a.profile,a.ping,a.usage,a.feedback],['','Local example','23 ms','2 GB','ok']);
  assert.deepEqual([b.node,b.profile,b.usage,b.buttons],['Example','','',[]]);
  status.extras.profile = 'https://private.invalid/password';
  cards.update(context,status,true);
  await tick();
  assert.equal(f.updates.at(-2).profile,'');
  f.tickets.set('15',randomUUID());
  assert.deepEqual(f.readCardPreferences(context,'15',f.tickets.get('15')), {buttons:[],details:false,hideNode:true});
  f.deleteCardPreferences(context,'15');
  assert.deepEqual(f.readCardPreferences(context,'15',ticket),f.defaultCardPreferences());

  // Exercise the foreground dispatcher. A route never saves settings,
  // updates a subscription or starts a VPN without the in-app action.
  const rootPage = read('ets/pages/Index.ets');
  const dispatcher = rootPage.slice(rootPage.indexOf('  private openCardView('), rootPage.indexOf('  private handleSystemAction('));
  const module = {};
  compile('const HdyPanel = {Quick:1,Nodes:2,Profiles:3};const VpnState = {Connected:2};' +
    'const CARD_ACTIONS=' + JSON.stringify(f.CARD_ACTIONS) + ';export class Page { ' + dispatcher + '}')(module);
  const refreshed = [];
  const page = Object.assign(new module.Page(), {
    active:true, visible:true, profiles:[{id:'one',remote:true}],
    showPanel(key) {this.panel = key;}, homeNodeAction(speed) {assert.equal(speed, false);this.panel = 2;},
    openSetting(name) { this.section = name; },
    text(zh) {return zh;}, getUIContext() {return {showAlertDialog: dialog => {this.dialog = dialog;}};},
    refreshProfile(id) { refreshed.push(id); }, toast() {}
  });
  page.openCardView('15','customize');
  assert.deepEqual([page.editingCard,page.section],['15','cards']);
  for (const action of f.CARD_ACTIONS) {
    page.openCardView('15',action);
    assert.deepEqual([page.panel,page.cardView],[1,action]);
  }
  page.openCardView('15','nodes');
  assert.equal(page.panel,2);
  page.openCardView('15','profiles');
  assert.equal(page.panel,3);
  page.openCardView('15','update');
  assert.deepEqual(refreshed, []);
  page.profiles = [{id:'two',remote:true}];
  page.dialog.secondaryButton.action();
  assert.deepEqual(refreshed, [], 'ignore profile changes while the confirmation is visible');
  page.openCardView('15','update');
  page.dialog.secondaryButton.action();
  assert.deepEqual(refreshed,['two']);
  page.section = 'feedback';
  page.openCardView('15','nodes');
  assert.equal(page.section,'feedback');
}

async function cardDisclosure() {
  const f = fixture(), cards = new f.SwitchCards();
  const id = '15', ticket = f.tickets.get(id), file = f.ticketFile(f.context,id) + '.options';
  async function publish() {
    cards.update(f.context, {state:'on', node:'Example', up:'—', down:'—', proxy:false,
      extras:{profile:'Trial', usage:'3 GB', enabled:['apps','share']}}, true);
    await tick();
    const {node,profile,usage,buttons,enabled} = f.last();
    return [node,profile,usage,buttons,enabled];
  }
  const hidden = ['','','',[],[]];
  assert.deepEqual(await publish(), ['Example','','',[],[]], 'legacy card without an options file');
  const settings = {buttons:['apps'], details:true, hideNode:true};
  f.saveCardPreferences(f.context,id,ticket,settings);
  assert.deepEqual(await publish(), ['','Trial','3 GB',['apps'],['apps']]);
  f.optionError = 13900013;
  assert.deepEqual(await publish(),hidden,'permission denied');
  f.optionError = 0;
  for (const bad of ['{', 'null', JSON.stringify({ticket,buttons:[],details:true}),
    JSON.stringify({...settings,ticket,hideNode:0}), JSON.stringify({...settings,ticket:randomUUID()})]) {
    f.options.set(file,bad);
    assert.deepEqual(await publish(),hidden,'missing or invalid authorization');
  }
  f.saveCardPreferences(f.context,id,ticket,{...settings,hideNode:false});
  assert.deepEqual(await publish(), ['Example','Trial','3 GB',['apps'],['apps']]);
  f.tickets.set(id,randomUUID());
  assert.deepEqual(await publish(),hidden,'reused form id');
}

async function cardLabels() {
  const f = fixture();
  const keys = ['extra','unblocker','ipv6','apps','share','kill','mode'];
  assert.deepEqual(f.CARD_ACTIONS,keys);
  assert.deepEqual([1,2,3].map(f.cardButtonLimit),[1,3,7]);
  assert.deepEqual(f.cardCaptions(keys,false),['落地','前置','IPv6','应用','共享','保护','VPN']);
  assert.deepEqual(f.cardCaptions(['mode'],true),['代理']);
  const cfg = {chainStatus:'extra_security',ipv6:true,appMode:'allow',allowConnectionFromLan:true,
    serviceMode:'proxy',killSwitch:true};
  assert.deepEqual(f.cardExtras(cfg).enabled,['extra','ipv6','apps','share','kill']);
  assert.deepEqual(f.cardExtras({chainStatus:'unblocker',serviceMode:'proxy'}).enabled,['unblocker','mode']);
  for (const dimension of [1,2,3]) {
    const buttons = f.displayedButtons(['ipv6','apps','mode','extra','share','kill','unblocker'],dimension);
    const view = Object.assign(new f.Card(),{buttons,captions:f.cardCaptions(buttons,true),lit:[]});
    assert.equal(view.label('ipv6'),'IPv6');
    assert.equal(view.label('ipv6',true),'IPv6，已关闭');
    view.lit = ['ipv6','mode'];
    assert.equal(view.label('ipv6'),'✓IPv6');
    assert.equal(view.label('ipv6',true),'IPv6，已开启');
    if (dimension > 1) assert.equal(view.label('mode'),'代理');
  }
}

async function cardLanguage() {
  assert.doesNotMatch(card,/^import\s/m,'standalone form must have no app imports');
  const f = fixture(), s = f.session;
  const ticket = f.tickets.get('15');
  const opts = {buttons:['ipv6','kill'],details:false,hideNode:true};
  const ability = Object.assign(new f.SwitchFormAbility(),{context:f.context});
  const add = () => ability.onAddForm({parameters:{formId:'15',dimension:3}});
  f.forms[0].dimension = 3;
  f.saveCardPreferences(f.context,'15',ticket,opts);
  assert.equal(add().english,false);
  s.init(f.context);
  s.setProfile({...f.profiles[0],name:'Undisclosed'},false,'',
    f.cardExtras({killSwitch:true,ipv6:true},{name:'Undisclosed'}));
  await tick();
  assert.deepEqual(f.last().captions,['IPv6','保护']);
  f.storage.set('hdyLanguage','en');
  s.foreground(false);
  await tick();
  assert.equal(f.last().english,true);
  assert.equal(f.last().state,'off');
  assert.equal(f.last().node,'');
  assert.equal(f.last().profile,'');
  assert.deepEqual(f.last().captions,['IPv6','Kill switch']);
  assert.deepEqual(f.last().enabled,['ipv6','kill']);
  const view = Object.assign(new f.Card(),f.last(),{lit:f.last().enabled});
  assert.equal(view.label('kill'),'✓Kill switch');
  assert.equal(view.label('kill',true),'Kill switch, on');
  assert.equal(view.status(),'Disconnected');
  view.change();
  assert.equal(f.posts.at(-1).params.hdyOp,'connect');
  for (const state of ['on','starting','stopping','blocked','unconfirmed','error','off']) {
    view.state = state;
    for (const proxy of [true,false]) {
      view.proxy = proxy;
      assert.doesNotMatch(view.status(),/[\u4e00-\u9fff]/);
    }
  }
  view.state = 'blocked';
  view.change();
  assert.equal(f.posts.at(-1).params.hdyOp,'disconnect');
  for (const [feedback,label] of [['busy','Updating'],['ok','Updated'],['failed','Failed']]) {
    view.feedback = feedback;
    assert.equal(view.updateStatus(),label);
  }
  f.storage.delete('hdyLanguage');
  assert.equal(add().english,true,'cold form creation retains the language without a window');
  assert.deepEqual(add().captions,['IPv6','Kill switch']);
  f.saveCardPreferences(f.context,'15',ticket,{...opts,buttons:f.CARD_ACTIONS});
  const wide = add();
  assert.deepEqual(wide.captions,['Exit','In','IPv6','Apps','LAN','KS','VPN']);
  assert.deepEqual(wide.spoken,['Exit proxy','Entry proxy','IPv6','Per-app routing','Share on LAN',
    'Kill switch','Service mode, VPN']);
  assert.ok(wide.captions.every(c => c.length <= 4));
  const dense = Object.assign(new f.Card(),wide,{lit:['kill']});
  assert.equal(dense.label('kill'),'✓KS');
  assert.equal(dense.label('kill',true),'Kill switch, on');
  assert.equal(dense.label('apps',true),'Per-app routing, off');
  f.locale = 'en-US';
  f.storage.set('hdyLanguage','zh');
  s.foreground(true);
  await tick();
  assert.equal(f.last().english,false);
  assert.equal(add().english,false);
  f.storage.set('hdyLanguage','system');
  s.foreground(false);
  await tick();
  assert.equal(f.last().english,true);
  f.locale = 'zh-Hans';
  assert.equal(add().english,false);
  s.foreground(true);
  await tick();
  assert.equal(f.last().english,false);
  assert.deepEqual(f.calls,[]);
  assert.equal(f.last().ticket,ticket);
}

async function exitGroupCard() {
  const f = fixture(), s = f.session, c = f.controller;
  s.init(f.context);
  const main = {...f.profiles[0],name:'Profile',upload:1024,download:2048,unlimited:true};
  const hop = {updatedAt:123,nodes:['Exit A','Exit B']};
  const cfg = {chainStatus:'extra_security',chainNode:AUTO_NODE};
  const extras = f.cardExtras(cfg,main,hop,'Exit A',13);
  assert.deepEqual([extras.noticeSpeed, extras.noticeNames, extras.usage], [true,false,'3.0 KB / ∞']);
  for (const total of [10 * 1024 ** 4,10 * 1024 ** 4 + 1]) {
    const data = {...main,total,unlimited:false};
    assert.equal(f.cardExtras(cfg,data).usage.endsWith('∞'),f.noQuotaLimit(data));
  }
  const redacted = f.cardExtras({...cfg,noticeNames:true,noticeSpeed:false}, {...main,protectedConfig:true},hop,'Exit A',13);
  assert.deepEqual([redacted.profile,redacted.usage,redacted.exit.active,redacted.exit.names,redacted.ping],
    ['','','',[],'']);
  assert.deepEqual([redacted.noticeSpeed,redacted.noticeNames],[false,true]);
  s.setProfile(f.profiles[0],false,'Main',extras);
  c.emit(VpnState.Connected);
  await tick();
  assert.equal(f.last().node, 'Exit A');
  assert.equal(f.last().ping, '13 ms');
  assert.equal(JSON.stringify(f.last()).includes('Exit B'), false);
  f.result = JSON.stringify({code:0,active:1,delay:29});
  c.onTraffic(1024,1024);
  await tick();
  assert.deepEqual(f.polls.at(-1),['chainCardStatus',-1,'123']);
  assert.equal(f.last().node,'Exit B');
  assert.equal(f.last().ping,'29 ms');
  f.now += 4000;
  f.result = JSON.stringify({code:0,distributed:true,active:-1,recent:0,delay:46});
  c.onTraffic(2048,4096);
  await tick();
  assert.equal(f.last().node,'Exit A');
  assert.equal(f.last().ping,'46 ms');
  const calls = f.polls.length;
  s.setProfile({...f.profiles[0],protectedConfig:true,selected:AUTO_NODE},false,'Hidden');
  f.now += 4000;
  c.onTraffic(4096,8192);
  await tick();
  assert.equal(f.last().node,'');
  assert.equal(f.polls.length,calls, 'a protected group has no public node labels to refresh');
}

(async () => {
  for (const run of [desktopRegistration, independentCardViews, cardDisclosure, cardLabels, cardLanguage, exitGroupCard, commands, backgroundCall, coldStart, cardStartupPolicy, staleSpinner, restrictions, publishing, traffic, shortcutStaysForeground,
    cancellation, resetRates, replaceSession, replaceAttachment, failedLookup, staleLookup, foregroundNode,
    terminalDelivery, disclosureDelivery, deliveryBudget]) {
    try {
      await run();
      console.log('PASS desktop session', run.name);
    } catch (err) {
      console.error('FAIL desktop session', run.name, err);
      process.exitCode = 1;
    }
  }
})().catch(err => { console.error(err); process.exitCode = 1; });
