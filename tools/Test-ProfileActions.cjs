// Run after Use-DevEco.ps1. No device, clipboard or subscription is accessed.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const source = name => fs.readFileSync(path.join(__dirname, '../entry/src/main/ets', name + '.ets'), 'utf8');
const compile = code => ts.transpileModule(code, {
  compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
}).outputText;

const helpers = {};
new Function('exports', compile(source('profiles/ProfilePaste')))(helpers);
const { profileText, pasteError } = helpers;
const HdyPanel = { Add: 1, Profiles: 2, Details: 3, Updates: 4, Nodes: 5, Logs: 6, Quick: 7 };
const HdyCoreState = { Loading: 0, Ready: 1, Failed: 2 };
const VpnState = { Idle: 0, Starting: 1, Connected: 2, Stopping: 3, Failed: 4, Reloading: 5, Blocked: 6 };
const PasteButtonOnClickResult = { SUCCESS: 0, FAILURE: 1 };
const hour = 3600000;
const now = 1_700_000_000_000;
const tick = () => new Promise(resolve => setImmediate(resolve));
const ids = items => items.map(p => p.id);
function moduleUnderTest(name, dependencies = {}) {
  const mod = {};
  new Function('exports', 'require', compile(source('profiles/' + name)))(mod, id => dependencies[id] ?? {});
  return mod;
}
const report = moduleUnderTest('ProfileReport');
const management = moduleUnderTest('ProfileManagement', { './ProfileReport': report });
const schedule = moduleUnderTest('ProfileSchedule');
const {matchesAutoRegions} = moduleUnderTest('../settings/AutoRegions', {
  '../components/NodeRegion': moduleUnderTest('../components/NodeRegion')
});
const { normalizeProfileLink, wrappedSubscription } = moduleUnderTest('ProfileInputs', { './ProfileFiles': moduleUnderTest('ProfileFiles') });
const { subscriptionOrigin } = moduleUnderTest('ProfileOverrides', {
  '@kit.ArkTS': {url: {URL: {parseURL: input => new URL(input)}}}
});
const { profileSource, SubscriptionJob } = moduleUnderTest('Subscription', { './ProfileReport': report });

// Exercise production actions independently of ArkUI's declarative builder syntax.
const index = source('pages/Index');
const actions = [
  'prepare', 'openSetting', 'importOrigin', 'sourceOrigin', 'tabLabel', 'beginFileAuth', 'endFileAuth',
  'editContent', 'clearDraft', 'paste', 'pasteClicked', 'showManual', 'showPanel', 'preview', 'inputContext',
  'incoming', 'chooseImport', 'importCurrent', 'allowDirect', 'addFree', 'chooseDuplicate', 'canChange', 'apply', 'refreshProfile',
  'beginProfileChange', 'syncProfileSession', 'showProfileResult', 'refreshFailed', 'profileChangeFailed', 'retryUnlock',
  'refreshed', 'flash', 'notifyFailure', 'toast', 'stop', 'selectProfile', 'pinProfile', 'backToProfiles',
  'editProfile', 'detailProfile', 'saveDetail', 'removeProfile', 'batchUpdate', 'failedProfiles',
  'staleProfiles', 'clearStale', 'scheduleUpdates', 'panelHeight', 'saveAutoMode', 'persistSettings',
  'rulesUpdated', 'networkOptions', 'confirmRebuild', 'failedLogin', 'loginIfNeeded', 'submitLogin', 'cancelLogin',
  'matchesRegions', 'forgetExits', 'exitScope', 'eventMessage',
  'activeLabel', 'activeMode', 'activeName', 'activeDescription', 'hopProfile', 'loadHopCatalog', 'text', 'isHopExit', 'homeMember', 'displayHop', 'hopName', 'member', 'inspect', 'secondaryView'
].map(name => {
  const match = index.match(new RegExp('^  private (?:async )?' + name + '\\([\\s\\S]*?^  }', 'm'));
  assert.ok(match, name);
  return match[0];
});
actions.push(index.match(/^  private connectionChanged = [\s\S]*?^  };/m)[0]);

function fixture() {
  // Never bind a real timer, device service or network API.
  const ui = {};
  const timers = new Map();
  let serial = 0;
  let incoming = [];
  const imports = [], requests = [], events = [], toasts = [], restarts = [], rebuilds = [], reloads = [], stops = [];
  const replacements = [];
  const fake = {
    ...moduleUnderTest('NodeDiagnostics'), matchesAutoRegions,
    localizedMode: (label,language) => language === 'en' && label === '轮询' ? 'Round robin' : label,
    useEnglish: choice => choice === 'en',
    emptyHop: () => ({code:0, selected:-1, active:-1, testing:false, delays:[]}),
    tunnelRouteKey: c => JSON.stringify(c.tunExcludeRanges ?? []),
    ...management, ...schedule, ...report, core: {}, profileText, pasteError, normalizeProfileLink, VpnState,
    wrappedSubscription, subscriptionOrigin, profileSource, SubscriptionJob,
    SETTINGS_UNAVAILABLE: 'settings locked', databaseName: async (_, name) => name,
    loadSettings: () => fake.readSettings(), hasOldStores: async () => false,
    ProfileStore: class { constructor() { fake.profileOpens++; } },
    profileOpens: 0, NodeSession: class { connect() {} },
    AUTO_NODE: '#hdy-auto#', autoModeLabel: config => config.label,
    nodeLabel: name => name.replace('🇯🇵 ', ''), async ensureRules() {}, async discardRules() {},
    async saveSettings(_ctx, settings) {
      if (fake.failWrite) throw new Error('设置未保存');
      fake.nextSettings = settings;
      if (fake.interrupt) fake.interrupt();
    },
    HdyPanel, HdyCoreState, PasteButtonOnClickResult, Date: { now: () => now }, $r: id => id,
    setTimeout(fn, ms) { timers.set(++serial, { fn, ms }); return serial; },
    clearTimeout(id) { timers.delete(id); },
    async consumeIncoming() { const items = incoming; incoming = []; return items; },
    async pickProfiles() { return fake.picked; },
    async scanProfile(_context, album) { return album ? fake.album : fake.camera; }
  };
  new Function('exports', ...Object.keys(fake), compile('export class Actions {\n' + actions.join('\n') + '\n}'))(
    ui, ...Object.values(fake));
  const items = [
    { id: 'a', name: 'Alpha', nodes: ['1', '2'], selected: '1', remote: true, updatedAt: now - 2 * hour },
    { id: 'b', name: 'Beta', nodes: ['3'], selected: '3', remote: true, updatedAt: now - 5 * hour },
    { id: 'c', name: 'Charlie', nodes: ['4'], selected: '4', remote: false, updatedAt: now - 3 * hour }
  ];
  const store = {
    async list() { return items.map(p => ({ ...p })); },
    async refresh(id, agent, auth) {
      requests.push([id, agent, auth]);
      const p = items.find(p => p.id === id);
      p.updatedAt++;
      return { ...p, contentChanged: true };
    },
    async select(id, selected) {
      const [p] = items.splice(items.findIndex(p => p.id === id), 1);
      items.unshift({ ...p, selected });
    },
    async remove(id) { items.splice(items.findIndex(p => p.id === id), 1); },
    async pin(id, pinned) { items.find(p => p.id === id).pinned = pinned; },
    async findSource() { return ''; },
    async importProfile(...args) { imports.push(args); return { nodes: ['Demo'] }; }
  };
  const page = Object.assign(new ui.Actions(), {
    syncDesktop() {}, loadCatalog() {},
    active: true, visible: true, storesReady: true, sheetVisible: true, panel: HdyPanel.Add, pasteTicket: 0, pasting: false,
    store, files: [], importRows: [], authRow: '', retryFiles: new Map(), pendingInputs: [], inputName: '', inputText: '', inputOrigin: '', username: '', password: '',
    coreStatus: HdyCoreState.Ready, profiles: items.map(p => ({ ...p })), nodeView: { testing: false }, flags: [],
    config: { userAgent: 'test', chainStatus: 'off' }, saving: false, refreshingId: '', switching: -2,
    vpnStatus: VpnState.Idle, sessionId: 'session-1', batchRows: [], batchRunning: false,
    flagScope:'', flagEpoch:0, revision:0, hopRequest:0,
    controller: {
      networkRevision() { return page.revision; },
      connectedSession() {
        return [VpnState.Connected, VpnState.Blocked].includes(page.vpnStatus) ? page.sessionId : '';
      },
      settingsSession() {
        return page.vpnStatus === VpnState.Reloading ? page.sessionId : this.connectedSession();
      },
      restart(id, replaceTunnel = false) {
        if (!id || id !== this.settingsSession()) return;
        restarts.push(id);
        if (replaceTunnel) rebuilds.push(id);
      },
      reload(replace = false) { reloads.push(page.sessionId); replacements.push(replace); },
      async disconnect() { stops.push(page.sessionId); }
    },
    record(text, warning = false) { events.push([text, warning]); },
    handleSystemAction() {}, pageVisibility() {}, checkVersion() {}, ruleSchedule: {configure() {}},
    getUIContext: () => ({
      getHostContext: () => ({}),
      getPromptAction: () => ({ showToast: ({ message }) => toasts.push(message) }),
      showAlertDialog: dialog => { page.dialog = dialog; }
    })
  });
  const apply = page.apply.bind(page);
  page.apply = (...args) => {
    const busy = page.saving;
    const result = apply(...args);
    if (!busy) page.done = result;
    return result;
  };
  return {
    page, items, store, toasts, events, requests, restarts, rebuilds, reloads, replacements, stops, imports, timers, fake,
    enqueue: inputs => { incoming = inputs; page.incomingSerial = 1; }
  };
}

const link = 'https://example.invalid/config';
async function run() {
  {
    const {page,store,requests}=fixture();
    const start = Promise.withResolvers();
    store.refresh = async (id, agent, auth, secret, job) => {
      requests.push(id);
      job.start();
      start.resolve();
      return job.wait(new Promise(()=>{}));
    };
    const run = page.batchUpdate(page.profiles);
    await start.promise;
    assert.ok(page.canCancel);
    assert.ok(page.showBatch);
    page.sheetVisible=false;
    page.showPanel(HdyPanel.Updates);
    assert.equal(page.panel,HdyPanel.Updates);
    page.download.cancel();
    await run;
    assert.deepEqual(requests,['a']);
    assert.equal(page.batchRunning,false);
    assert.equal(page.batchStopped,true);
    assert.equal(page.canCancel,false);
    assert.equal(page.batchRows.some(row=>row.failed),false);
    console.log('PASS minimize, reopen and cancel a running batch without starting the next row');
  }
  {
    const {page,imports}=fixture();
    page.addFree({title:'Test',sublink:link,features:['fragment']});
    await page.done;
    assert.equal(imports[0][8],12);
    assert.deepEqual(imports[0][9],['fragment']);
    page.showPanel(HdyPanel.Add);
    page.showManual(link);
    page.periodChanged=true;
    page.period=2;
    page.hours='0';
    await page.importCurrent();
    assert.match(page.issue,/8760/);
    page.hours='48';
    await page.importCurrent();
    assert.equal(imports[1][8],48);
    assert.equal(imports[1][9],undefined);
    page.showPanel(HdyPanel.Add);
    page.showManual(link);
    page.periodChanged=true;
    page.period=1;
    await page.importCurrent();
    assert.equal(imports[2][8],-1);
    console.log('PASS explicit and disabled intervals on add, validated hours and no catalog setting spillover');
  }
  {
    const { page } = fixture();
    page.showManual();
    assert.equal(page.sourceOrigin(), '');
    page.editContent('https://one.invalid/path?secret=hidden#name');
    assert.equal(page.sourceOrigin(), 'https://one.invalid');
    page.editContent('http://two.invalid:8080/a');
    assert.equal(page.sourceOrigin(), 'http://two.invalid:8080');
    page.editContent('https://user:pass@three.invalid/path');
    assert.equal(page.sourceOrigin(), '');
    page.editContent(link);
    page.clearDraft();
    assert.equal(page.sourceOrigin(), '');
    for (const [language, home, settings] of [['zh', '主页', '设置'], ['en', 'Home', 'Settings'], ['zh', '主页', '设置']]) {
      page.language = language;
      assert.deepEqual([page.tabLabel(0), page.tabLabel(1)], [home, settings]);
    }
    assert.match(index, /Text\(this\.sourceOrigin\(\)\)/);
    assert.match(index, /Text\(this\.tabLabel\(index\)\)/);
    console.log('PASS live origin changes, credential rejection, draft reset and tab language changes');
  }
  {
    const {page, store, fake} = fixture();
    const calls = [];
    assert.equal(page.importOrigin('hiddify://import/https://sub.invalid:8080/config?key=token#bank.example'),
      'https://sub.invalid:8080');
    assert.equal(page.importOrigin('https://user:pass@demo.invalid:8080'), '');
    assert.equal(page.importOrigin('vless://test@demo.invalid:80'), '');
    fake.picked = [{name:'First',text:link},{name:'Second',text:'https://auth.invalid/b'}, {name:'Third',text:'https://auth.invalid/c'}];
    store.importProfile = async (text,name,ua,copy,auth,secret) => {
      calls.push([name,auth,secret]);
      if (name === 'Second' && !auth) throw new report.ProfileAccessError(report.ProfileAccess.Login);
      if (name === 'Second' && !secret) throw new report.ProfileAccessError(report.ProfileAccess.Password);
      if (name === 'Third' && !secret) throw new report.ProfileAccessError(report.ProfileAccess.Password);
      return {nodes:['Example']};
    };
    await page.chooseImport('file');
    await page.importCurrent();
    assert.equal(page.retryFiles.size, 2);
    assert.equal(page.importRows[1].challenge,'auth');
    page.beginFileAuth(page.importRows[1]);
    assert.equal(page.sourceOrigin(), 'https://auth.invalid');
    page.username = 'demo';
    page.password = 'temporary';
    await page.importCurrent();
    assert.equal(page.importRows[1].challenge,'both');
    assert.ok(page.authRequired && page.needsUnlock);
    page.unlockPassword = 'second-secret';
    await page.importCurrent();
    assert.equal(page.password, '');
    assert.equal(page.unlockPassword, '');
    assert.equal(page.sourceOrigin(), '');
    assert.equal(page.importRows[2].challenge,'unlock');
    page.beginFileAuth(page.importRows[2]);
    page.unlockPassword = 'unlock';
    await page.importCurrent();
    assert.deepEqual(calls.map(c => c[0]), ['First','Second','Third','Second','Second','Third']);
    assert.deepEqual(calls[3][1], {username:'demo',password:'temporary'});
    assert.deepEqual(calls[4].slice(1),[{username:'demo',password:'temporary'},'second-secret']);
    assert.equal(calls[5][1],undefined);
    assert.equal(calls[5][2],'unlock');
    assert.equal(page.retryFiles.size, 0);
    assert.equal(page.importRows.filter(r => r.failed).length, 0);
    assert.doesNotMatch(JSON.stringify(page.importRows), /https:|temporary|unlock/);
  }
  {
    const {page, store} = fixture();
    page.profiles.push({id:'d',name:'D',remote:true},{id:'e',name:'E',remote:true});
    for(const item of page.profiles) item.failedSince = now - 74 * hour;
    page.config.chainProfileId = 'b';
    page.pruneIds = ['a','b','c','e'];
    let removed;
    store.removeFailed = async profiles => {removed = ids(profiles)};
    page.clearStale();
    assert.equal(removed,undefined);
    page.dialog.secondaryButton.action();
    await page.done;
    assert.deepEqual(removed,['e']);
  }
  console.log('PASS subscription host, isolated multi-file challenges and selective stale cleanup');
  {
    const {page, fake} = fixture();
    Object.assign(page, {attached: true, store: undefined, sheetVisible: false, tab: 0, theme() {}});
    fake.readSettings = async () => { throw Error(fake.SETTINGS_UNAVAILABLE); };
    const checkBlocked = () => {
      page.showPanel(HdyPanel.Add);
      page.showPanel(HdyPanel.Quick);
      assert.equal(page.sheetVisible, false);
      page.openSetting('apps');
      assert.equal(page.tab, 0);
    };
    await page.prepare();
    assert.equal(page.allowSeparateStores, true);
    checkBlocked();
    assert.equal(fake.profileOpens, 0);
    fake.readSettings = async () => ({});
    fake.core.check = async () => 42;
    page.reloadProfiles = async () => { checkBlocked(); };
    page.scheduleUpdates = () => {};
    await page.prepare();
    assert.equal(fake.profileOpens, 1);
    page.showPanel(HdyPanel.Add);
    assert.equal(page.sheetVisible, true);
    page.openSetting('apps');
    assert.equal(page.tab, 1);
  }
  console.log('PASS imports and settings wait for the recovered profile database');
  for (const status of [VpnState.Starting, VpnState.Stopping, VpnState.Failed, VpnState.Idle]) {
    const {page, store, restarts, reloads, toasts} = fixture();
    const session = 'login-attempt';
    const failed = {profile:'a', key:'3'.repeat(64), protocol:'sstp-client', fingerprint:'AD:'.repeat(31)+'AD'};
    const retries = [];
    page.vpnStatus = VpnState.Starting;
    page.sheetVisible = false;
    store.vpnPrompt = async (id, hint) => {
      assert.equal(id,'a');
      assert.deepEqual(hint,failed);
      return {id, ...failed};
    };
    store.saveVpnLogin = async () => { page.vpnStatus = status; };
    page.controller.retryLogin = id => {
      retries.push(id);
      return status !== VpnState.Idle;
    };
    page.failedLogin(JSON.stringify([failed]),session);
    await tick();
    assert.equal(page.promptSession,session);
    await page.submitLogin('','');
    assert.deepEqual(retries,[session]);
    assert.deepEqual(toasts,status === VpnState.Idle ? ['已保存'] : []);
    assert.equal(page.vpnPrompt, undefined);
    assert.equal(page.promptSession, '');
    assert.deepEqual(restarts,[]);
    assert.deepEqual(reloads,[]);
  }
  console.log('PASS trust confirmation preserves the original login attempt while the connection state changes');
  {
    const {page} = fixture();
    Object.assign(page.config, { chainGroup:true, chainStatus:'extra_security', chainProfileId:'b', chainNode:'3' });
    const hop = page.profiles[1];
    page.hopState = { active:0, delays:[56], uploads:[10], downloads:[20], testing:false };
    assert.deepEqual(page.secondaryView().values, { delays:[56], uploads:[10], downloads:[20] });
    let q;
    const reply = {code:0, meta:{index:0, server:{country:'JP'}, exit:{country:'DE',ip:'192.0.2.1'}}};
    page.controller.diagnostics = async input => {
      q = JSON.parse(input);
      return JSON.stringify(reply);
    };
    page.vpnStatus = VpnState.Connected;
    page.flags = [];
    page.observedExit = '';
    assert.equal((await page.inspect('locate',0,[],true)).code,0);
    assert.deepEqual(q,{op:'locate',index:0,sites:[],secondary:true,revision:String(hop.updatedAt)});
    assert.equal(page.observedExit,reply.meta.exit.ip);
    assert.deepEqual(page.flags,[], 'never store exit metadata against the main group');
    page.observedExit = '';
    hop.protectedConfig = true;
    await page.inspect('metadata',0,[],true);
    assert.equal(page.observedExit,'');
    hop.protectedConfig = false;
    await page.inspect('metadata',0);
    assert.equal(page.observedExit,'', 'entry metadata must not supply the displayed exit address');
    page.controller.diagnostics = async () => {
      page.profiles[1] = {...hop, updatedAt:hop.updatedAt+1};
      return JSON.stringify(reply);
    };
    assert.equal((await page.inspect('inspectStatus',0,[],true)).code,14);
    assert.equal(page.observedExit,'');
    console.log('PASS exit diagnostics separated by group and revision, protected and stale data withheld');
  }
  {
    const {page} = fixture();
    const profile = page.profiles[0];
    profile.nodes = ['🇯🇵 东京 01', '香港 02'];
    profile.selected = '#hdy-auto#';
    page.config.label = '最低延迟';
    page.nodeView = {active:0, distributed:false};
    assert.equal(page.activeLabel(), '', 'never display a stale automatic node offline');
    assert.equal(page.activeName(), '自动选择 · 最低延迟');
    page.vpnStatus = VpnState.Connected;
    assert.equal(page.activeLabel(), '🇯🇵 东京 01');
    assert.equal(page.activeName(), '东京 01');
    assert.equal(page.activeMode(), '最低延迟');
    page.nodeView = {active:0,distributed:true,recent:-1};
    page.config.label = '轮询';
    assert.equal(page.activeLabel(), '');
    assert.equal(page.activeName(), '自动选择 · 轮询');
    page.nodeView.recent = 1;
    assert.equal(page.activeName(), '香港 02');
    assert.equal(page.activeDescription(), '选择节点，最近分配，香港 02，自动选择，轮询');
    profile.selected = profile.nodes[0];
    assert.equal(page.activeName(), '东京 01');
    assert.equal(page.activeMode(), '');
    assert.equal(page.activeDescription(), '选择节点，东京 01');
    page.language = 'en';
    profile.selected = '#hdy-auto#';
    page.nodeView.recent = -1;
    assert.equal(page.activeName(), 'Auto · Round robin');
    Object.assign(page.config, {chainGroup:true, chainStatus:'extra_security',chainProfileId:'b',chainNode:'#hdy-auto#'});
    page.hopState = {active:-1};
    assert.equal(page.displayHop(), 'Auto');
    assert.equal(page.homeMember(), -1);
    page.hopState.active = 0;
    page.profiles[1].nodes = ['自动选择'];
    assert.equal(page.homeMember(), 0);
    assert.equal(page.displayHop(), '自动选择', 'do not translate a user-supplied node name');
    console.log('PASS home flag source, title and accessible name follow the selected or latest assigned member');
  }
  {
    const {page, store, items, restarts, reloads, replacements, fake} = fixture();
    const calls = [];
    page.session = {
      async cancelOffline() { calls.push('cancel'); },
      async settingsChanged() { calls.push('change'); },
      display() { calls.push('resume'); }
    };
    page.vpnStatus = VpnState.Connected;
    const next = {...page.config,autoMode:'spread',balancerStrategy:'consistent-hashing'};
    assert.equal(await page.persistSettings(next), true);
    assert.equal(items[0].selected, '#hdy-auto#');
    assert.equal(page.profiles[0].selected, '#hdy-auto#');
    assert.equal(items[1].selected, '3');
    assert.equal(fake.nextSettings, next);
    assert.deepEqual(restarts, []);
    assert.deepEqual(reloads, ['session-1']);
    assert.deepEqual(calls, ['cancel','change','resume']);
    await store.select('a', '2');
    page.profiles = await store.list();
    assert.equal(await page.persistSettings({...next,intervalSec:60}), true);
    assert.equal(items[0].selected, '2');
    assert.deepEqual(restarts, []);
    assert.deepEqual(reloads, ['session-1','session-1']);
    page.sessionId = 'session-2';
    assert.equal(await page.persistSettings({...next,balancerStrategy:'round-robin'}), true);
    assert.equal(items[0].selected, '#hdy-auto#');
    assert.deepEqual(restarts, []);
    assert.deepEqual(reloads, ['session-1','session-1','session-2']);
    fake.interrupt = () => { page.sessionId = 'session-3'; };
    assert.equal(await page.persistSettings({...next,autoMode:'first-alive'}), true);
    assert.deepEqual(restarts, []);
    assert.deepEqual(replacements, [true,false,true]);
    assert.equal(page.saving, false);
    console.log('PASS strategy and algorithm changes switch to auto once, preserving later sessions and manual picks');
  }
  {
    const {page, items, fake, restarts, reloads} = fixture();
    page.vpnStatus = VpnState.Connected;
    const limited = {...page.config, autoRegions:['JP'], preferSameRegion:true};
    assert.ok(await page.persistSettings(limited));
    assert.equal(items[0].selected, '1');
    assert.deepEqual(restarts, []);
    const auto = {...limited, autoMode:'stable'};
    assert.equal(await page.persistSettings(auto), false);
    assert.equal(fake.nextSettings, limited);
    assert.equal(items[0].selected, '1');
    assert.deepEqual(restarts, []);
    page.flags = [{index:0,server:'DE',exit:'JP'}];
    page.nodeView.excluded = [0];
    assert.equal(await page.persistSettings(auto), false);
    assert.equal(fake.nextSettings, limited);
    page.nodeView.excluded = [];
    assert.ok(await page.persistSettings(auto));
    assert.equal(items[0].selected, '#hdy-auto#');
    const priorReloads = reloads.length;
    assert.equal(await page.persistSettings({...auto,autoRegions:['DE']}), false);
    assert.equal(fake.nextSettings, auto);
    assert.equal(page.config, auto);
    assert.deepEqual(restarts, []);
    assert.equal(reloads.length, priorReloads);
    console.log('PASS region changes retain manual selection and reject empty Auto without saving or reconnecting');
  }
  {
    const {page, fake, replacements} = fixture();
    const profile = page.profiles[0];
    profile.selected = '#hdy-auto#';
    profile.nodes = ['🇩🇪 Berlin'];
    const jp = {...page.config, autoRegions:['JP']};
    page.vpnStatus = VpnState.Connected;
    page.controller.diagnostics = async () => JSON.stringify({
      code:0, meta:{index:0,server:{country:'DE'},exit:{country:'JP',ip:'192.0.2.1'}}
    });
    const measure = async () => {
      assert.equal((await page.inspect('locate',0)).code, 0);
      assert.equal(page.flags[0].exit, 'JP');
    };
    await measure();
    assert.ok(await page.persistSettings(jp));
    page.connectionChanged(VpnState.Reloading,'');
    assert.equal(page.observedExit, '', 'do not reuse a raw exit address after a reload');
    page.connectionChanged(VpnState.Connected,'');
    assert.equal(page.flags[0].exit, 'JP');
    assert.ok(await page.persistSettings({...jp, autoMode:'stable'}));
    assert.deepEqual(replacements,[false,true]);
    page.connectionChanged(VpnState.Reloading,'');
    page.revision++;
    page.connectionChanged(VpnState.Connected,'');
    assert.deepEqual(page.flags, [], 'a network change during a reload invalidates the snapshot');
    await measure();
    page.connectionChanged(VpnState.Connected,'网络已断开，等待恢复');
    assert.deepEqual(page.flags, []);
    await measure();
    page.connectionChanged(VpnState.Stopping,'');
    assert.deepEqual(page.flags, []);
    page.connectionChanged(VpnState.Connected,'');
    await measure();
    profile.updatedAt++;
    page.connectionChanged(VpnState.Reloading,'');
    assert.deepEqual(page.flags, []);
    page.connectionChanged(VpnState.Connected,'');
    await measure();
    page.sessionId = 'new-session';
    page.connectionChanged(VpnState.Connected,'');
    assert.deepEqual(page.flags, []);
    await measure();
    const chain = {...page.config, chainStatus:'unblocker', chainProfileId:'b', chainNode:'3'};
    assert.equal(await page.persistSettings(chain), false, 'a new chain must not depend on old observations');
    assert.equal(fake.nextSettings.chainStatus, 'off');
    assert.ok(await page.persistSettings({...chain,autoRegions:['DE']}));
    assert.deepEqual(page.flags, []);
    await measure();
    page.profiles[1].updatedAt++;
    page.connectionChanged(VpnState.Reloading,'');
    assert.deepEqual(page.flags, []);
    page.connectionChanged(VpnState.Connected,'');
    const pending = page.inspect('locate',0);
    page.connectionChanged(VpnState.Connected,'正在验证网络连接');
    assert.equal((await pending).code,14);
    assert.deepEqual(page.flags, [], 'late results cannot restore invalid observations');
    console.log('PASS measured exit survives same-path reload, not network, chain, revision, stop or session changes');
  }
  {
    const {page, fake, reloads} = fixture();
    const profile = page.profiles[0];
    profile.selected = '#hdy-auto#';
    profile.nodes = ['🇯🇵 Tokyo','🇩🇪 Berlin'];
    profile.keepTop = {countries:['DE'],tags:[]};
    const jp = {...page.config, autoRegions:['JP']};
    page.vpnStatus = VpnState.Connected;
    assert.equal(await page.persistSettings(jp), false);
    profile.keepTop.tags = ['removed-node'];
    assert.equal(await page.persistSettings(jp), false);
    assert.equal(fake.nextSettings, undefined);
    assert.deepEqual(reloads, []);
    assert.ok(await page.persistSettings({...jp, autoRegions:['JP','DE']}));
    profile.keepTop.tags = [profile.nodes[0]];
    assert.ok(await page.persistSettings(jp));
    assert.equal(fake.nextSettings, jp);
    console.log('PASS region restrictions intersect active Keep Top countries unless explicit tags still match');
  }
  {
    const {page, fake, restarts, reloads} = fixture();
    page.vpnStatus = VpnState.Connected;
    const local = {...page.config, userAgent:'different', killSwitchHold:true, quickItems:['rules']};
    assert.ok(await page.persistSettings(local));
    assert.deepEqual(reloads, []);
    assert.ok(await page.persistSettings({...local, intervalSec:90}));
    assert.deepEqual(reloads, ['session-1']);
    assert.ok(await page.persistSettings({intervalSec:90, ...local}));
    assert.deepEqual(reloads, ['session-1']);
    page.vpnStatus = VpnState.Reloading;
    assert.ok(await page.persistSettings({...local, intervalSec:120}));
    assert.deepEqual(reloads, ['session-1', 'session-1']);
    assert.equal(await page.persistSettings({...local, mtu:1420}), false);
    page.vpnStatus = VpnState.Connected;
    fake.failWrite = true;
    assert.equal(await page.persistSettings({...local, intervalSec:140}), false);
    fake.failWrite = false;
    fake.interrupt = () => { page.vpnStatus = VpnState.Idle; };
    assert.ok(await page.persistSettings({...local, intervalSec:160}));
    assert.deepEqual(reloads, ['session-1', 'session-1']);
    assert.deepEqual(restarts, []);
    console.log('PASS network changes reload, display-only settings, failed writes and manual stops do not');
  }
  {
    const {page, fake, restarts, rebuilds, reloads, stops} = fixture();
    page.vpnStatus = VpnState.Connected;
    page.config = {...page.config, killSwitch:true, appMode:'all', mtu:1380};
    const next = {...page.config, mtu:1420};
    for (const cancel of ['cancel', 'primaryButton']) {
      const save = page.persistSettings(next);
      assert.match(page.dialog.message, /流量可能直连/);
      if (cancel === 'cancel') page.dialog.cancel();
      else page.dialog.primaryButton.action();
      assert.equal(await save, false);
      assert.equal(page.writing, false);
      assert.equal(fake.nextSettings, undefined);
      assert.deepEqual(restarts, []);
    }
    const save = page.persistSettings(next);
    assert.equal(await page.persistSettings({...next, intervalSec:90}), false);
    page.dialog.secondaryButton.action();
    assert.equal(await save, true);
    assert.deepEqual(restarts, ['session-1']);
    assert.deepEqual(rebuilds, ['session-1']);
    assert.deepEqual(reloads, []);
    assert.equal(page.config.mtu, 1420);
    page.vpnStatus = VpnState.Blocked;
    page.rulesUpdated();
    assert.deepEqual(reloads, []);
    page.vpnStatus = VpnState.Connected;
    page.rulesUpdated();
    assert.deepEqual(reloads, ['session-1']);
    page.sessionId = 'session-2';
    const both = page.persistSettings({...next, autoMode:'first-alive', appMode:'include', apps:['demo.app']});
    page.dialog.secondaryButton.action();
    assert.equal(await both, true);
    assert.deepEqual(rebuilds, ['session-1', 'session-2']);
    assert.deepEqual(restarts, rebuilds);
    assert.deepEqual(reloads, ['session-1']);
    page.vpnStatus = VpnState.Blocked;
    assert.ok(await page.persistSettings({...page.config, killSwitch:false}));
    assert.deepEqual(stops, ['session-2']);
    assert.deepEqual(reloads, ['session-1']);
    console.log('PASS guarded tunnel rebuild requires confirmation, cancellation commits nothing and rule reload respects block');
  }
  {
    const {page, restarts} = fixture();
    const replace = [];
    page.controller.reload = (force = false) => replace.push(force);
    page.vpnStatus = VpnState.Connected;
    for (const change of [{killSwitch:true}, {killSwitchCustomRouting:true},
      {killSwitchCustomRouting:false}, {killSwitch:false}]) {
      assert.ok(await page.persistSettings({...page.config,...change}));
    }
    assert.deepEqual(replace, [true, false, true, false]);
    assert.deepEqual(restarts, []);
    console.log('PASS tightening protection retires old direct sockets on the existing TUN');
  }
  {
    const {page, items, restarts, fake} = fixture();
    const next = {...page.config,autoMode:'first'};
    page.vpnStatus = VpnState.Connected;
    fake.failWrite = true;
    assert.equal(await page.persistSettings(next), false);
    assert.equal(items[0].selected, '1');
    assert.equal(page.profiles[0].selected, '1');
    assert.equal(page.saving, false);
    assert.equal(page.writing, false);
    fake.failWrite = false;
    const provider = fixture();
    provider.page.vpnStatus = VpnState.Idle;
    assert.equal(await provider.page.persistSettings({...next,chainStatus:'extra_security',chainMode:'warp'}), true);
    assert.equal(provider.items[0].selected, '#hdy-auto#');
    page.vpnStatus = VpnState.Starting;
    assert.equal(await page.persistSettings(next), false);
    assert.equal(fake.nextSettings, undefined);
    page.vpnStatus = VpnState.Idle;
    assert.equal(await page.persistSettings(next), true);
    assert.equal(items[0].selected, '#hdy-auto#');
    assert.deepEqual(restarts, []);
    console.log('PASS automatic selection rollback, provider selection, starting and offline changes');
  }
  {
    const { page } = fixture();
    Object.assign(page, { insetBottom: 28, keyboard: 0, manual: false, issue: '' });
    const height = () => {
      const value = page.panelHeight();
      assert.match(value, /^\d+(?:\.\d+)?vp$/);
      return parseFloat(value);
    };
    const options = height();
    page.manual = true;
    const form = height();
    assert.ok(form > options);
    page.keyboard = 314;
    assert.equal(height() - 314, form, 'keyboard must not consume space reserved for paste and add');
    page.authRequired = true;
    assert.ok(height() >= form + 314 + 2 * 48);
    page.keyboard = 0;
    page.authRequired = false;
    assert.equal(height(), form);
    page.manual = false;
    page.insetBottom += 12;
    assert.equal(height(), options + 12);
    page.panel = HdyPanel.Profiles;
    page.profiles = page.profiles.slice(0, 1);
    const single = height();
    page.batchRunning = true;
    assert.ok(height() >= single + 44, 'progress report needs its own row');
    console.log('PASS compact profile sheets reserve keyboard, gesture area and update report space');
  }

  assert.equal(profileText(['  abc\n', link]), 'abc');
  assert.equal(profileText(['', ' ' + link]), link);
  assert.equal(profileText(['<b>label</b>', 'file:///local', 'content:bad', 'datashare:bad', 'intent:bad']), '');
  assert.equal(profileText(['file:///local', '<b>label</b>', link]), link);
  assert.equal(profileText(['  readable  ']), 'readable');
  assert.equal(profileText([]), '');
  assert.match(pasteError(-8), /8 MiB/);
  assert.match(pasteError(12900003), /稍后/);
  assert.match(pasteError(27787277), /稍后/);
  console.log('PASS paste candidate filtering, plain text, URI, rich text and malformed records');

  {
    const { page, fake } = fixture();
    let resolve, reads = 0;
    fake.core.readPaste = () => {
      reads++;
      return new Promise(r => { resolve = r; });
    };
    page.pasteClicked(PasteButtonOnClickResult.FAILURE, 2);
    await page.paste(PasteButtonOnClickResult.FAILURE);
    assert.equal(reads, 0);
    assert.match(page.issue, /粘贴/);
    const paste = () => page.paste(PasteButtonOnClickResult.SUCCESS);
    page.pasteClicked(PasteButtonOnClickResult.SUCCESS, 0);
    await paste();
    assert.equal(reads, 1);
    resolve([link]);
    await tick();
    assert.equal(page.inputText, link);
    assert.equal(page.pasting, false);
    const late = paste();
    page.editContent('typed');
    resolve(['stale']);
    await late;
    assert.equal(page.inputText, 'typed');
    const closed = paste();
    page.clearDraft();
    resolve(['stale']);
    await closed;
    assert.equal(page.inputText, '');
    fake.core.readPaste = async () => { throw { code: 201 }; };
    await paste();
    assert.match(page.issue, /粘贴授权/);
    assert.equal(page.pasting, false);
    fake.core.readPaste = async () => [];
    await paste();
    assert.match(page.issue, /没有可粘贴/);
    console.log('PASS paste success, duplicate click, manual edit, dismissal, permission and empty clipboard');
  }

  {
    const { page, requests, events, toasts, timers } = fixture();
    page.sheetVisible = false;
    const pending = Promise.withResolvers();
    page.store.refresh = (...args) => { requests.push(args); return pending.promise; };
    page.refreshProfile('a');
    assert.equal(page.refreshingId, 'a');
    assert.ok(page.saving);
    page.refreshProfile('a');
    await tick();
    page.refreshProfile('a');
    assert.equal(requests.length, 1);
    assert.equal(events.length, 0);
    assert.ok(page.saving);
    pending.resolve({ contentChanged: false });
    assert.ok(await page.done);
    assert.deepEqual(requests.map(args => args.slice(0, 2)), [['a', 'test']]);
    assert.ok(requests[0][4] instanceof SubscriptionJob);
    assert.deepEqual(events, [['订阅已更新，共 2 个节点', false]]);
    assert.equal(toasts.at(-1), events[0][0]);
    assert.equal(page.refreshingId, '');
    assert.equal(page.saving, false);
    assert.equal(page.outcome, 1);
    assert.equal(page.outcomeId, 'a');
    timers.get(page.flashTimer).fn();
    assert.equal(page.outcome, 0);
    console.log('PASS duplicate refresh prevention, terminal feedback and spinner cleanup');
  }

  {
    const { page, events, toasts, restarts, stops } = fixture();
    page.panel = HdyPanel.Profiles;
    page.vpnStatus = VpnState.Connected;
    const before = page.profiles;
    const refresh = page.store.refresh;
    page.store.refresh = async () => { throw Error('无法下载订阅'); };
    page.refreshProfile('a');
    assert.equal(await page.done, false);
    assert.deepEqual(page.profiles, before);
    assert.ok(page.sheetVisible);
    assert.deepEqual(events, [['订阅更新失败', true]]);
    assert.equal(toasts.at(-1), '更新失败，无法下载订阅');
    assert.equal(page.outcome, -1);
    assert.equal(page.refreshingId, '');
    assert.equal(page.saving, false);
    page.store.refresh = refresh;
    page.refreshProfile('b');
    assert.ok(await page.done);
    assert.equal(toasts.at(-1), '订阅已更新，共 1 个节点');
    assert.deepEqual(restarts, []);
    assert.deepEqual(stops, []);
    console.log('PASS failed active refresh retains the session, unrelated updates leave it alone');
  }

  {
    const { page, items, store, restarts, stops } = fixture();
    page.vpnStatus = VpnState.Connected;
    page.refreshProfile('a');
    assert.ok(await page.done);
    assert.deepEqual(restarts, ['session-1']);
    assert.deepEqual(stops, []);
    assert.ok(!page.dialog);
    const refresh = store.refresh;
    store.refresh = async (...args) => ({ ...await refresh(...args), contentChanged: false });
    page.refreshProfile('a');
    assert.ok(await page.done);
    page.pinProfile(page.profiles[1]);
    assert.ok(await page.done);
    assert.equal(restarts.length, 1);
    store.refresh = async (...args) => {
      const saved = await refresh(...args);
      page.sessionId = 'session-2';
      return saved;
    };
    page.refreshProfile('a');
    assert.ok(await page.done);
    assert.equal(restarts.length, 1);
    assert.equal(items[0].id, 'a');
    console.log('PASS reconnect only on changed active content and never restart a newer session');
  }

  {
    const { page, restarts, stops } = fixture();
    page.vpnStatus = VpnState.Connected;
    page.selectProfile(page.profiles[1], '3');
    assert.ok(await page.done);
    assert.equal(page.profiles[0].id, 'b');
    page.selectProfile(page.profiles[0], '3');
    assert.deepEqual(restarts, ['session-1']);
    page.batchRows = page.profiles.map(management.pendingUpdate);
    page.removeProfile('b');
    page.dialog.primaryButton.action();
    assert.equal(page.profiles[0].id, 'b');
    page.dialog.secondaryButton.action();
    assert.ok(await page.done);
    assert.ok(!ids(page.batchRows).includes('b'));
    assert.deepEqual(stops, ['session-1']);
    assert.deepEqual(restarts, ['session-1']);
    console.log('PASS active selection restarts once; active removal stops instead of switching silently');
  }

  {
    const { page, items, store, restarts } = fixture();
    page.vpnStatus = VpnState.Connected;
    page.editProfile(page.profiles[0], false);
    store.edit = async () => { throw Error('无法解析订阅'); };
    assert.equal(await page.saveDetail('Test', 'bad', 1), false);
    assert.equal(page.panel, HdyPanel.Details);
    assert.deepEqual(restarts, []);
    const original = page.profiles[0];
    store.edit = async (id, name, content, hours, revision, login) => {
      assert.equal(id, original.id);
      assert.equal(revision, original.updatedAt);
      assert.equal(login, undefined);
      items[0].name = name;
      items[0].intervalHours = hours;
      if (content !== 'original') items[0].updatedAt++;
    };
    assert.ok(await page.saveDetail('Renamed', 'original', 2));
    assert.equal(page.panel, HdyPanel.Profiles);
    assert.equal(page.profiles[0].name, 'Renamed');
    assert.deepEqual(restarts, []);
    page.editProfile(page.profiles[0], false);
    assert.ok(await page.saveDetail('Renamed', 'changed', 2));
    assert.deepEqual(restarts, ['session-1']);
    console.log('PASS edit errors keep the editor open, metadata stays connected, content changes restart');
  }

  {
    const { page, requests, restarts } = fixture();
    for (const state of [VpnState.Starting, VpnState.Stopping]) {
      page.vpnStatus = state;
      page.refreshProfile('a');
      assert.equal(await page.done, false);
    }
    page.vpnStatus = VpnState.Connected;
    page.switching = 2;
    page.refreshProfile('a');
    assert.equal(await page.done, false);
    assert.deepEqual(requests, []);
    assert.deepEqual(restarts, []);
    console.log('PASS guard updates while the VPN or node is transitioning');
  }

  {
    const { page, items } = fixture();
    const pinned = { ...items[1], pinned: true };
    const others = [items[0], items[2], pinned, { ...items[1], id: 'd', name: 'Delta' }];
    assert.deepEqual(ids(management.displayProfiles(others, 'newest')), ['a', 'b', 'c', 'd']);
    assert.deepEqual(ids(management.displayProfiles(others, 'oldest')), ['a', 'b', 'd', 'c']);
    assert.deepEqual(ids(management.displayProfiles(others, 'az')), ['a', 'b', 'c', 'd']);
    assert.deepEqual(ids(management.displayProfiles(others, 'za')), ['a', 'b', 'd', 'c']);
    assert.deepEqual(ids(others), ['a', 'c', 'b', 'd']);
    assert.deepEqual(management.displayProfiles([], 'az'), []);
    assert.equal(management.needsRestart(items, [{ ...items[0], selected: '2' }], '', []), true);
    assert.equal(management.needsRestart(items, [items[0]], 'b', []), true);
    assert.equal(management.needsRestart(items, [items[0]], '', []), false);
    assert.equal(management.needsRestart([], page.profiles, '', []), false);
    console.log('PASS active-first view sorting, pinned rows and selected/chain restart detection');
  }

  {
    const { page, store, requests, events, restarts } = fixture();
    page.vpnStatus = VpnState.Connected;
    page.config.chainStatus = 'unblocker';
    page.config.chainProfileId = 'b';
    const started = Promise.withResolvers();
    const pending = Promise.withResolvers();
    const refresh = store.refresh;
    store.refresh = async (...args) => {
      const result = await refresh(...args);
      if (args[0] === 'a') { started.resolve(); await pending.promise; }
      return result;
    };
    const run = page.batchUpdate(page.profiles);
    await started.promise;
    const snapshot = page.batchRows;
    assert.equal(page.refreshingId, 'a');
    assert.equal(page.batchRunning, true);
    assert.deepEqual(ids(snapshot), ['a', 'b']);
    page.sheetVisible = false;
    page.showPanel(HdyPanel.Updates);
    assert.ok(page.sheetVisible);
    assert.equal(page.panel, HdyPanel.Updates);
    await page.batchUpdate(page.profiles);
    assert.equal(requests.length, 1);
    assert.equal(restarts.length, 0);
    pending.resolve();
    await run;
    assert.equal(snapshot[0].result, '');
    assert.deepEqual(requests.map(args => args[0]), ['a', 'b']);
    assert.equal(page.batchRunning, false);
    assert.equal(page.refreshingId, '');
    assert.equal(management.updateSummary(page.batchRows), '已更新 2 / 2');
    // ArkUI captures by-value builder arguments at mount. The open report must
    // subscribe to replacement snapshots for the summary, progress and list.
    const builder = index.match(/^  resultList\([\s\S]*?^  }/m)[0];
    assert.match(builder, /updateSummary\(importing \? this\.importRows : this\.batchRows,/);
    assert.match(builder, /value: this\.batchRows\.filter\(/);
    assert.match(builder, /ForEach\(importing \? this\.importRows : this\.batchRows,/);
    assert.deepEqual(restarts, ['session-1']);
    assert.equal(events.filter(([text]) => text.includes('重新连接')).length, 1);
    console.log('PASS sequential remote batch, immutable progress, no duplicate and one restart for both hops');
  }

  {
    const { page, store, events, restarts } = fixture();
    page.vpnStatus = VpnState.Connected;
    const original = page.profiles[0];
    const refresh = store.refresh;
    store.refresh = async (...args) => {
      if (args[0] === 'a') throw Error('订阅服务器返回 HTTP 404');
      return refresh(...args);
    };
    await page.batchUpdate(page.profiles);
    assert.deepEqual(ids(page.failedProfiles()), ['a']);
    assert.equal(page.batchRows[1].failed, false);
    assert.deepEqual(page.profiles[0], original);
    assert.equal(management.updateSummary(page.batchRows), '已更新 1 / 2，失败 1');
    assert.ok(events.at(-1)[1]);
    assert.deepEqual(restarts, []);
    store.refresh = refresh;
    await page.batchUpdate(page.failedProfiles());
    assert.deepEqual(ids(page.batchRows), ['a']);
    assert.deepEqual(restarts, ['session-1']);
    console.log('PASS batch errors preserve active selection and retry only the failed profile');
  }

  {
    const { page, store, requests, timers, restarts } = fixture();
    page.sheetVisible = false;
    page.profiles[0].intervalHours = 1;
    page.profiles[1].intervalHours = -1;
    page.scheduleUpdates();
    assert.equal(timers.get(page.updateTimer).ms, schedule.CHECK_MS);
    page.sheetVisible = true;
    timers.get(page.updateTimer).fn();
    assert.equal(requests.length, 0);
    assert.equal(timers.get(page.updateTimer).ms, 30000);
    page.sheetVisible = false;
    timers.get(page.updateTimer).fn();
    assert.ok(await page.done);
    await tick();
    assert.deepEqual(requests.map(r => r[0]), ['a']);
    assert.deepEqual(restarts, []);
    page.visible = false;
    page.scheduleUpdates();
    assert.ok(!timers.has(page.updateTimer));
    page.visible = true;
    const refresh = store.refresh;
    store.refresh = async (...args) => {
      page.visible = false;
      return refresh(...args);
    };
    await page.batchUpdate(page.profiles, true);
    assert.deepEqual(requests.map(r => r[0]), ['a', 'a']);
    assert.equal(page.batchRows[1].result, '');
    assert.equal(page.batchRunning, false);
    console.log('PASS timer respects foreground, open editors, disabled schedules and mid-batch backgrounding');
  }

  {
    const { page } = fixture();
    const failed = now - 72 * hour;
    page.config.chainProfileId = 'b';
    page.profiles = page.profiles.map(p => ({ ...p, failedSince: failed }));
    page.profiles.push({ id: 'd', remote: true, failedSince: failed + 1 });
    page.profiles.push({ id: 'e', remote: true, failedSince: failed });
    assert.deepEqual(ids(page.staleProfiles()), ['e']);
    console.log('PASS stale cleanup excludes active, chain, local and recent failures');
  }

  {
    const { page, fake, imports, enqueue } = fixture();
    const input = { name: 'Preview', text: 'hiddify://import/' + encodeURIComponent(link) };
    enqueue([input]);
    page.showManual('unsaved', 'Keep this');
    await page.incoming();
    assert.equal(page.inputText, 'unsaved');
    page.sheetVisible = false;
    await page.incoming();
    assert.equal(page.panel, HdyPanel.Add);
    assert.ok(page.sheetVisible && page.manual);
    assert.equal(page.inputName, 'Preview');
    assert.deepEqual(imports, []);
    await page.importCurrent();
    assert.deepEqual(imports.map(args => args.slice(0, 7)), [[link, 'Preview', 'test', false, undefined, '', true]]);
    assert.ok(imports[0][7] instanceof SubscriptionJob);
    assert.equal(page.inputText, '');
    page.showPanel(HdyPanel.Add);
    fake.camera = [{ name: 'Camera', text: link }];
    fake.album = [{ name: 'Album', text: link }];
    await page.chooseImport('scan');
    assert.equal(page.inputName, 'Camera');
    await page.chooseImport('album');
    assert.equal(page.inputName, 'Album');
    assert.equal(imports.length, 1);
    const late = Promise.withResolvers();
    fake.picked = late.promise;
    const selection = page.chooseImport('file');
    page.clearDraft();
    late.resolve([input]);
    await selection;
    assert.equal(page.inputName, '');
    assert.equal(page.picking, false);
    console.log('PASS external intents, scanner and album require confirmation; late file results are discarded');
  }

  {
    const { page, store, imports } = fixture();
    const login = { username: 'reader', password: 'test-only' };
    const write = store.importProfile;
    store.importProfile = async (...args) => {
      if (!args[4]) throw new report.ProfileAccessError(report.ProfileAccess.Login);
      return write(...args);
    };
    page.showManual(link, 'A');
    await page.importCurrent();
    assert.equal(page.authRequired, true);
    assert.equal(page.inputText, link);
    assert.equal(page.sheetVisible, true);
    page.username = ' ' + login.username + ' ';
    page.password = login.password;
    await page.importCurrent();
    assert.deepEqual(imports[0].slice(0, 5), [link, 'A', 'test', false, login]);
    assert.equal(page.username, '');
    assert.equal(page.password, '');
    assert.equal(page.authRequired, false);
    page.showPanel(HdyPanel.Add);
    page.showManual(link);
    Object.assign(page, { ...login, authRequired: true });
    page.editContent('https://other.invalid/profile');
    assert.equal(page.username, '');
    assert.equal(page.password, '');
    assert.equal(page.authRequired, false);
    console.log('PASS Basic challenge stays on the form and changing the source discards credentials');
  }

  {
    const { page, store } = fixture();
    page.showManual(link, 'A');
    for (const kind of [report.ProfileAccess.Login, report.ProfileAccess.Password, report.ProfileAccess.WrongPassword]) {
      const forged = Object.assign(Error(new report.ProfileAccessError(kind).message), {kind});
      store.importProfile = async () => { throw forged; };
      await page.importCurrent();
      assert.equal(page.authRequired, false);
      assert.equal(page.needsUnlock, false);
      assert.equal(page.issue, forged.message);
    }
    const challenge = new report.ProfileAccessError(report.ProfileAccess.Password);
    challenge.message = 'PRIVATE_SECRET https://example.invalid';
    store.importProfile = async () => { throw challenge; };
    await page.importCurrent();
    assert.equal(page.needsUnlock, true);
    assert.equal(page.issue, '未能保存配置，请重试');
    assert.equal(page.inputText,link);
    assert.equal(report.profileChallenge(challenge,true),'both');
    console.log('PASS only typed access errors request credentials, regardless of wording or safe display fallback');
  }
  {
    const { page, store, restarts, stops } = fixture();
    page.vpnStatus = VpnState.Connected;
    page.sheetVisible = false;
    const before = page.profiles;
    const refresh = store.refresh;
    const unlock = new report.ProfileAccessError(report.ProfileAccess.Password);
    store.refresh = async () => { throw Error(unlock.message); };
    page.refreshProfile('a');
    assert.equal(await page.done,false);
    assert.equal(page.sheetVisible,false);
    store.refresh = async (id,agent,auth,secret) => {
      if (!secret) throw unlock;
      if (secret !== 'temporary') throw new report.ProfileAccessError(report.ProfileAccess.WrongPassword);
      return refresh(id,agent,auth);
    };
    page.refreshProfile('a');
    assert.equal(await page.done,false);
    assert.equal(page.sheetVisible,true);
    assert.equal(page.unlockRefresh,'a');
    assert.equal(page.needsUnlock,true);
    page.unlockPassword = 'wrong';
    await page.retryUnlock();
    assert.equal(page.unlockPassword,'');
    assert.equal(page.unlockRefresh,'a');
    assert.deepEqual(page.profiles,before);
    assert.deepEqual(restarts,[]);
    assert.deepEqual(stops,[]);
    page.unlockPassword = 'temporary';
    await page.retryUnlock();
    assert.deepEqual(restarts,['session-1']);
    assert.equal(page.unlockPassword,'');
    assert.equal(page.unlockRefresh,'');
    assert.equal(page.sheetVisible,false);
    console.log('PASS a rejected unlock preserves the active subscription and only a successful retry reconnects');
  }

  {
    const { page, imports, toasts, fake } = fixture();
    fake.picked = [
      { name: 'A', text: link }, { name: 'bad', text: '', error: '文件不可读' },
      { name: 'B', text: 'https://other.invalid/list' }, { name: 'blocked', text: 'file:///secret' }
    ];
    await page.chooseImport('file');
    assert.equal(page.files.length, 4);
    Object.assign(page, { username: 'old', password: 'secret', authRequired: true });
    await page.importCurrent();
    assert.deepEqual(imports.map(args => args[1]), ['A', 'B']);
    assert.ok(imports.every(args => args[4] === undefined));
    assert.equal(page.password, '');
    assert.equal(page.files.length, 0);
    assert.equal(page.sheetVisible, true);
    assert.match(management.updateSummary(page.importRows, true), /已导入 2 份，失败 2 份/);
    assert.deepEqual(page.importRows.map(row => row.name), ['A','bad','B','blocked']);
    assert.equal(page.importRows[1].result, '文件不可读');
    assert.match(page.importRows[3].result, /链接无效/);
    assert.equal(toasts.length, 0);
    assert.doesNotMatch(JSON.stringify(page.importRows), /https?:|secret|file:|old/);
    page.clearDraft();
    assert.deepEqual(page.importRows, []);
    console.log('PASS multi-file partial success isolates errors and never reuses single-link credentials');
  }

  {
    const { page, toasts, items, store, events } = fixture();
    const omissions = report.nodeOmissions({invalid:2,unsupported:1,dependent:1,filtered:3,reason:'invalidLink'});
    const imported = { ...items[0], omissions };
    store.importProfile = async () => imported;
    page.showManual(link);
    await page.importCurrent();
    assert.match(toasts.at(-1), /2 个节点，跳过 4 个，按规则筛除 3 个/);
    assert.equal(toasts.at(-1).split('\n').length, 2);
    assert.match(toasts.at(-1), /链接格式或参数有误/);
    items[0] = imported;
    page.refreshProfile('a');
    await page.done;
    assert.match(toasts.at(-1), /订阅已更新，共 2 个节点，跳过 4 个/);
    assert.equal(events.at(-1)[1], true);
    page.editProfile(page.profiles[0], false);
    store.edit = async () => { items[0].updatedAt++; };
    assert.ok(await page.saveDetail('A','valid',2));
    assert.match(toasts.at(-1), /已保存，2 个节点，跳过 4 个/);
    await page.batchUpdate(page.profiles);
    assert.match(management.updateSummary(page.batchRows), /已更新 2 \/ 2，跳过 4 个节点/);
    assert.match(page.batchRows[0].result, /无法解析 2、协议或选项不支持 1、依赖其他节点 1/);
    assert.deepEqual(page.failedProfiles(), []);
    console.log('PASS per-revision warnings on import, refresh, edit and batch distinguish skipped from filtered');
  }

  {
    const { page, store, fake, events, toasts, restarts } = fixture();
    fake.picked = [
      { name: 'a', fileName: 'demo.json', text: 'broken' },
      { name: 'b', fileName: link + '?token=PRIVATE', text: 'https://private.invalid' }
    ];
    store.importProfile = async () => { throw Error('PRIVATE_IO ' + link); };
    await page.chooseImport('file');
    await page.importCurrent();
    assert.equal(await page.done, false);
    assert.equal(page.sheetVisible, true);
    assert.equal(page.issue, '');
    assert.equal(page.files.length, 0);
    assert.deepEqual(page.importRows.map(row => row.name), ['demo.json', '配置文件 2']);
    assert.ok(page.importRows.every(row => row.failed));
    assert.deepEqual(restarts, []);
    assert.doesNotMatch(JSON.stringify([page.importRows, toasts, events]), /PRIVATE|https?:|secret|file:/);
    assert.equal(report.nodeOmissions({ invalid: -1, reason: link, unsupported: '3' }), undefined);
    assert.equal(report.nodeOmissions({ invalid: 1, reason: link }).reason, undefined);
    console.log('PASS all-failed file imports report each error without a URL, token or untrusted native reason');
  }

  {
    for (const decision of ['cancel', 'primaryButton', 'secondaryButton']) {
      const { page, store, imports, requests, restarts } = fixture();
      page.vpnStatus = VpnState.Connected;
      store.findSource = async () => 'b';
      page.showManual(link, 'copy');
      const action = page.importCurrent();
      await tick();
      if (decision === 'cancel') page.dialog.cancel();
      else page.dialog[decision].action();
      await action;
      assert.equal(page.saving, false);
      assert.equal(imports.length, decision === 'primaryButton' ? 1 : 0);
      if (decision === 'primaryButton') assert.equal(imports[0][3], true);
      assert.equal(requests.length, decision === 'secondaryButton' ? 1 : 0);
      assert.equal(restarts.length, decision === 'secondaryButton' ? 1 : 0);
      if (decision === 'cancel') assert.equal(page.inputText, link);
      if (decision === 'secondaryButton') assert.equal(page.profiles[0].id, 'b');
    }
    console.log('PASS duplicate cancellation, save-as-copy and reuse of the existing remote profile');
  }
}
run().catch(error => { console.error(error); process.exitCode = 1; });
