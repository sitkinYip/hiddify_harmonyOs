// Run with DevEco's TypeScript loader. No device, real credentials or requests.
const assert = require('node:assert/strict');
const path = require('node:path');
const fs = require('node:fs');
const ts = require(path.join(process.env.DEVECO_SDK_HOME, 'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const read = file => fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/', file + '.ets'), 'utf8');
const load = (source, mocks = {}, storage, supported = true) => {
  const code = ts.transpileModule(source, { compilerOptions: {
    target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS
  }}).outputText;
  const out = {};
  new Function('exports', 'require', 'AppStorage', 'canIUse', code)(out, name => mocks[name], storage, () => supported);
  return out;
};
// Model the part of ArkUI's navigation stack that owns each page's viewport.
{
  const { syncSettingsPath } = load(read('settings/SettingsNavigation'));
  const pages = [];
  const actions = [];
  const stack = {
    getAllPathName: () => pages.map(p => p.name),
    pushPathByName(name, _, animated) { pages.push({ name, offset: 0 }); actions.push(['push', animated]); },
    popToIndex(index, animated) { pages.splice(index + 1); actions.push(['pop', animated]); },
    clear(animated) { pages.length = 0; actions.push(['clear', animated]); }
  };
  const go = (name, quick = false, animate = true) => {
    syncSettingsPath(stack, name, quick, animate);
    return stack.getAllPathName();
  };
  assert.deepEqual(go('about'), ['about']);
  pages[0].offset = 337;
  assert.deepEqual(go('feedback'), ['about', 'feedback']);
  assert.equal(pages[1].offset, 0);
  assert.deepEqual(go('about'), ['about']);
  assert.equal(pages[0].offset, 337);
  assert.deepEqual(go(''), []);
  assert.deepEqual(go('about'), ['about']);
  assert.equal(pages[0].offset, 0);
  go('');
  assert.deepEqual(go('cards', false, false), ['general', 'cards']);
  assert.deepEqual(actions.slice(-2), [['push', false], ['push', false]]);
  assert.deepEqual(go('proxyLan'), ['inbound', 'proxyLan']);
  assert.deepEqual(go('apps'), ['routing', 'apps']);
  assert.deepEqual(go('chainProfile'), ['chain', 'chainProfile']);
  const draft = pages[0];
  assert.deepEqual(go('chainNode'), ['chain', 'chainNode']);
  assert.equal(pages[0], draft);
  assert.deepEqual(go('chain'), ['chain']);
  assert.equal(pages[0], draft);
  go('');
  assert.deepEqual(go('apps', true), ['apps']);
  go('', true);
  assert.deepEqual(go('exchange', true), ['routing', 'exchange']);
  go('routing', true);
  assert.deepEqual(go('apps', true), ['routing', 'apps']);
  assert.deepEqual(go('proxyLocal', true), ['proxyLocal']);
  assert.deepEqual(go('filterNet'), ['advanced', 'filterNet']);

  // A save completing during the pop animation must not close the parent
  // or a second visit to the same import screen.
  const source = read('settings/SettingsPage');
  const { ImportHost } = load('export class ImportHost {\n' +
    source.slice(source.indexOf('  private finishImport('), source.indexOf('  private openQuickChain(')) + '\n}');
  const host = Object.assign(new ImportHost(), {
    section: 'exchange', paths: stack, navigationEpoch: 1,
    navigate(to) { this.section = to; this.navigationEpoch++; go(to); }
  });
  go('exchange');
  const late = host.finishImport('exchange');
  host.back('exchange');
  late();
  assert.equal(host.section, 'routing');
  host.navigate('exchange');
  late();
  assert.equal(host.section, 'exchange');
  host.finishImport('exchange')();
  assert.equal(host.section, 'routing');
  console.log('PASS independent settings navigation, deep links, draft retention and late completion');
}
// A scroll must never start an animation on the row under the first finger.
for (const name of ['settings/SettingsWidgets', 'settings/ChainQuick', 'components/HdyProfileCard']) {
  const source = read(name);
  assert.doesNotMatch(source, /\.onTouch\(|TouchType\.Down/, name);
  assert.match(source, /tapFeedback\(this\.getUIContext\(\)/, name);
}
const {tapFeedback} = load('const Curve = { EaseOut: 0 };\n' + read('components/TapFeedback'));
const frames = [];
tapFeedback({keyframeAnimateTo: (_, keys) => keys.forEach(key => key.event())}, v => frames.push(v));
assert.deepEqual(frames, [true, false]);
tapFeedback({keyframeAnimateTo: () => { throw Error('detached'); }}, v => frames.push(v));
assert.equal(frames.at(-1), false);

const power = read('components/HdyConnectionButton');
const touch = {Down: 0, Move: 1, Up: 2, Cancel: 3};
const {Hold} = load('const TouchType = ' + JSON.stringify(touch) + '; const Curve = {};\n' +
  power.slice(power.indexOf('const HOLD_MS'), power.indexOf('const FLAT_BUTTON')) +
  'export class Hold {\n' + power.slice(power.indexOf('  private trackHold('), power.indexOf('  private ink(')) + '\n}');
const animations = [];
const button = Object.assign(new Hold(), { progress: 0, hold: false, getUIContext: () => ({
  animateTo: (params, cb) => { animations.push(params); cb(); }
}) });
const send = (type, y = 0) => button.trackHold({type, touches:[{windowX:0,windowY:y}]});
send(touch.Down);
send(touch.Move, 60);
send(touch.Up);
assert.equal(animations.length, 0);
button.hold = true;
send(touch.Down);
assert.ok(animations[0].delay > 0);
assert.equal(animations[0].duration + animations[0].delay, 1500);
send(touch.Move, 2);
assert.equal(animations.length, 1);
send(touch.Move, 20);
assert.equal(button.progress, 0);
assert.equal(button.holdCancelled, true);
send(touch.Down);
send(touch.Cancel);
assert.equal(button.progress, 0);
send(touch.Down);
assert.equal(button.holdCancelled, false);
send(touch.Up);
assert.equal(button.progress, 0);
console.log('PASS scroll-safe tap feedback and protected hold cancellation');
const release = load(read('settings/ReleaseInfo'));
const urls = load(read('profiles/PublicGithub'));
const entry = (tag_name, prerelease = false) => ({ tag_name, draft: false, prerelease, body: 'Fixes' });
const raw = JSON.stringify([entry('v1.9.0'), entry('v1.10.0'), entry('v2.0.0-rc.2'),
  entry('v2.0.0-rc.10'), { ...entry('v3.0.0'), draft: true }, entry('v1.10.0+6')]);
assert.equal(release.newerRelease(raw, '1.9.9', false).tag, 'v1.10.0');
assert.equal(release.newerRelease(raw, '1.9.9', true).tag, 'v2.0.0-rc.10');
assert.equal(release.newerRelease(raw, '2.0.0', true), undefined);
assert.equal(release.newerRelease('[]', '1.0.0', false), undefined);
assert.throws(() => release.newerRelease('{}', '1.0.0', false));
assert.throws(() => release.newerRelease(JSON.stringify([entry('../../')]), '1.0.0', false));
assert.throws(() => release.newerRelease(raw, '', false));
const malformed = { ...entry('v2.0.0'), html_url: 'https://untrusted.invalid/', body: 'hello\u202etest' };
assert.deepEqual(release.newerRelease(JSON.stringify([malformed]), '0.1.0', false),
  { tag: 'v2.0.0', notes: 'hellotest', beta: false });
assert.equal(release.checkDue(86400001, 1, true), true);
assert.equal(release.checkDue(86400000, 1, true), false);
assert.equal(release.checkDue(86400001, 0, false), false);
assert.equal(release.checkDue(3, 4, true), true);
assert.equal(release.suggestedRegion('CN', 'en', 0), 'cn');
assert.equal(release.suggestedRegion('US', 'zh', 480), 'other');
assert.equal(release.suggestedRegion('', 'fa', 270), 'af');
assert.equal(release.suggestedRegion('ID', 'id', 420), 'id');
assert.equal(release.suggestedRegion('', 'zh', 480), 'cn');
assert.equal(release.coreStamp('v6.2.1@' + 'a'.repeat(40)).length, 47);
assert.equal(release.appStamp('https://untrusted.invalid/'), '');
const scrubbed = release.cleanDescription('Example\nvless://test.invalid/secret\n192.0.2.10\npassword: hidden\n' +
  '-----BEGIN PRIVATE KEY-----\nSECRET\n-----END PRIVATE KEY-----\n');
assert.match(scrubbed, /Example/);
assert.doesNotMatch(scrubbed, /hidden|SECRET|192\.0|test\.invalid|secret/);
const calls = [];
let destroyed = 0, callback;
const storage = new Map([['hdyGithubMirror', 'https://mirror.example.org']]);
const batteryInfo = { batterySOC: 73 };
const accessibility = { onAnimationReduceStateChange: fn => { callback = fn; },
  offAnimationReduceStateChange: fn => { assert.equal(fn, callback); callback = undefined; },
  isAnimationReduceEnabledSync: () => false };
let systemLanguage = 'zh-Hans';
let marketRequests = 0, nativeDialogs = 0;
const market = {
  UpdateAvailableCode: { LATER_VERSION_NOT_EXIST: 0, LATER_VERSION_EXIST: 1 },
  ShowUpdateResultCode: { SHOW_DIALOG_SUCCESS: 0 },
  checkAppUpdate: async () => { marketRequests++; throw Error('unexpected market request'); },
  showUpdateDialog: async () => { nativeDialogs++; throw Error('unexpected market dialog'); }
};
const bundleManager = {
  BundleFlag: { GET_BUNDLE_INFO_WITH_APPLICATION: 1 },
  getBundleInfoForSelfSync: () => ({ appInfo: { appDistributionType: 'none', appProvisionType: 'debug' } })
};
const mocks = {
  '@kit.AppGalleryKit': {updateManager: market}, '@kit.AbilityKit': {bundleManager},
  '../profiles/PublicGithub': urls, './ReleaseInfo': release,
  '@kit.AccessibilityKit': { accessibility }, '@kit.BasicServicesKit': { batteryInfo },
  '@kit.NetworkKit': { http: {
    RequestMethod: { GET: 1 }, HttpDataType: { STRING: 2 },
    createHttp: () => ({
      request: async (url, options) => {
        calls.push(url);
        assert.equal(options.maxRedirects, 0);
        assert.equal(options.usingCache, false);
        return calls.length === 1 ? { responseCode: 403 } : { responseCode: 200, result: raw };
      }, destroy: () => destroyed++
    })
  }},
  '@kit.LocalizationKit': { i18n: { System: { getSystemLanguage: () => systemLanguage } } }
};
const api = load(read('settings/Experience'), mocks, storage);
const delivery = load(read('settings/Distribution'), mocks, storage);
const { Channel, channelLinks, resolveChannel, installedChannel, checkGallery, GalleryCheck } = delivery;
const motion = new api.MotionPreference();
const states = [];
motion.start(v => states.push(v), true);
callback(true);
callback(false);
batteryInfo.batterySOC = 4;
motion.display(true);
motion.display(false);
batteryInfo.batterySOC = 5;
motion.display(true);
motion.stop();
assert.deepEqual(states, [true, false, true, false, false, true]);
assert.equal(callback, undefined);
assert.equal(api.useEnglish('system'), false);
assert.equal(api.useEnglish('en'), true);
const quota = load(read('profiles/ProfileQuota'));
const cardSource = read('components/HdyProfileCard');
const cardModule = load(cardSource.slice(0,cardSource.indexOf('@Component')) +
  'export class Card {\n' + cardSource.slice(cardSource.indexOf('  private text('),cardSource.indexOf('  @Builder')) +
  '\n}', {'../settings/Experience':api,'../profiles/ProfileQuota':quota});
const card = Object.assign(new cardModule.Card(), {language:'system', main:true, upgrades:0, refreshing:false, outcome:0,
  profile:{name:'Demo', nodes:['A'], upload:0, download:0, total:0, expire:0}});
assert.equal(card.profileDescription(),'切换配置文件，Demo，1 个节点');
systemLanguage = 'en-US';
assert.equal(card.profileDescription(),'Switch profile, Demo, 1 node');
card.language = 'zh';
assert.equal(card.allowance(),'1 个节点');
systemLanguage = 'zh-Hans';
card.language = 'en';
card.profile.nodes.push('B');
assert.equal(card.allowance(),'2 nodes');
Object.assign(card.profile,{download:2048,total:4096});
assert.equal(card.allowance(),'2.0 KB / 4.0 KB');
assert.equal(card.expiry(),'No expiry');
card.profile.download = 4096;
assert.equal(card.expiry(),'Data limit reached');
card.profile.unlimited = true;
assert.equal(card.allowance(),'4.0 KB / Unlimited');
card.upgrades = 2;
assert.equal(card.upgradeMessage(),'Server update needed for 2 nodes');
card.profile.expire = 1;
assert.equal(card.expiry(),'Expired');
assert.doesNotMatch(card.profileDescription(),/[\u4e00-\u9fff]/);
const stamp = 1700000000000;
for (const [seconds,expected] of [[1,'Less than a day left'],[86400,'1 day left'],[172800,'2 days left'],
  [86400 * 366,'Over a year left']]) {
  card.profile.expire = stamp / 1000 + seconds;
  assert.equal(quota.quotaStatus(card.profile,stamp,true),expected);
}
for (const [seconds,expected] of [[0,'Just now'],[60,'1 min ago'],[3600,'1 hr ago'],[86400,'1 day ago'],
  [86400 * 2,'2 days ago']]) {
  assert.equal(quota.updatedAgo(stamp - 1000 * seconds,stamp,true),expected);
}
assert.equal(card.refreshDescription(),'Update subscription');
card.refreshing = true;
assert.equal(card.refreshDescription(),'Updating subscription');
card.refreshing = false;
card.outcome = -1;
assert.match(card.refreshDescription(),/Update failed/);
card.outcome = 1;
assert.equal(card.refreshDescription(),'Subscription updated');
card.main = false;
card.profile.lastFailure = '订阅服务器返回 HTTP 404，请检查订阅地址';
assert.match(card.profileDescription(),/HTTP 404/);
assert.doesNotMatch(card.profileDescription(),/[\u4e00-\u9fff]/);
card.profile.lastFailure = '网络异常';
assert.equal(card.updateFailure(),'Update failed. Previous profile kept.');
console.log('PASS profile card language, quota, update status, node count and accessibility');
const index = read('pages/Index');
assert.match(index, /!this\.introDone && noPreferences && !this\.oldStores && this\.profiles\.length === 0/);
assert.match(index, /registerPreferences\(\);/);
async function preferenceReset() {
  const state = new Map([['hdyIntroDone', true], ['hdySpeedDirection', 'both'], ['hdyAutoUpdate', true],
    ['hdyReleaseResult', 'old'], ['hdyNodeSort', 6], ['hdyVisible', true], ['unrelated', 'keep']]);
  state.setOrCreate = state.set;
  const register = (key, val) => { if (!state.has(key)) state.set(key, val); };
  const prefs = load('const PersistentStorage = require("storage");\n' + read('settings/UserPreferences'), {
    storage: { persistProp: register, persistProps: props => props.forEach(p => register(p.key, p.defaultValue)) }
  }, state);
  prefs.registerPreferences();
  assert.equal(state.get('hdySpeedDirection'), 'both');
  assert.equal(state.get('hdyAutoUpdate'), true);
  const source = read('settings/SettingsPage');
  const methods = source.slice(source.indexOf('  private async persist('), source.indexOf('  private choose('));
  const { Host } = load('export class Host {\n' + methods + '\n}');
  const page = Object.assign(new Host(), {orderPreview: [], navigationEpoch: 1, onSave: async () => false});
  await page.persist({}, false, undefined, prefs.resetPreferences);
  assert.equal(state.get('hdySpeedDirection'), 'both');
  page.onSave = async () => true;
  await page.persist({}, false);
  assert.equal(state.get('hdySpeedDirection'), 'both');
  await page.persist({}, false, undefined, prefs.resetPreferences);
  const defaults = new Map();
  const initial = load('const PersistentStorage = require("storage");\n' + read('settings/UserPreferences'), {
    storage: { persistProp: (k, v) => defaults.set(k, v),
      persistProps: props => props.forEach(p => defaults.set(p.key, p.defaultValue)) }
  });
  initial.registerPreferences();
  for (const [key, value] of defaults) {
    if (key !== 'hdyIntroDone') assert.equal(state.get(key), value, key);
  }
  assert.equal(state.get('hdyAutoUpdate'), false);
  assert.equal(state.get('hdySpeedDirection'), 'upload');
  assert.equal(state.get('hdySpeedSize'), 1);
  assert.equal(state.get('hdySpeedLimit'), 20);
  assert.equal(state.get('hdyReleaseResult'), '');
  assert.equal(state.get('hdyIntroDone'), true);
  assert.equal(state.get('hdyVisible'), true);
  assert.equal(state.get('unrelated'), 'keep');
  console.log('PASS explicit reset restores defaults only after settings save and keeps onboarding state');
}
const feedback = read('settings/HdyFeedback');
assert.doesNotMatch(feedback, /row\.message|\.nodes|\.selected|\.content|\.request\(/);
assert.match(feedback, /shareTextFile\(ctx, this\.preview/);
assert.match(feedback, /saveTextFile\(ctx, this\.preview/);
async function channelChecks() {
  const ctx = {resourceManager: {getStringByNameSync: key => {
    assert.equal(key, 'hdy_distribution');
    return 'auto';
  }}};
  assert.equal(installedChannel(ctx), Channel.Community);
  assert.equal(installedChannel({}), Channel.Unconfigured);
  for (const [build, profile, provision, expected] of [
    ['auto','none','debug',Channel.Community], ['auto','none','release',Channel.Community],
    ['auto','developer_id','release',Channel.Community], ['auto','app_gallery','release',Channel.AppGallery],
    ['auto','internaltesting','release',Channel.AppTest], ['auto','crowdtesting','release',Channel.AppTest],
    ['apptest','app_gallery','release',Channel.AppTest], ['apptest','none','debug',Channel.AppTest],
    ['appgallery','none','debug',Channel.AppGallery], ['appgallery','internaltesting','release',Channel.AppTest],
    ['auto','enterprise','release',Channel.Unconfigured], ['auto','none','',Channel.Unconfigured],
    ['','unknown','release',Channel.Unconfigured], ['unknown','none','debug',Channel.Unconfigured]
  ]) assert.equal(resolveChannel(build, profile, provision), expected);
  assert.equal(channelLinks(Channel.Community).feedback, release.PROJECT_URL + '/issues');
  for (const channel of [Channel.AppGallery, Channel.AppTest, Channel.Unconfigured]) {
    assert.doesNotMatch(channelLinks(channel).feedback || '', /github/i);
    await assert.rejects(delivery.queryRelease(channel, '0.1.0', false), /disabled/);
  }
  for (const channel of [Channel.AppTest, Channel.Community, Channel.Unconfigured]) {
    assert.equal(await checkGallery(channel, ctx, () => true), GalleryCheck.Unavailable);
  }
  const noKit = load(read('settings/Distribution'), mocks, storage, false);
  assert.equal(await noKit.checkGallery(Channel.AppGallery, ctx, () => true), GalleryCheck.Unavailable);
  assert.equal(marketRequests, 0);
  assert.equal(nativeDialogs, 0);
  let available = 0, result = 0, dialogs = 0;
  market.checkAppUpdate = async context => {
    assert.equal(context, ctx);
    return { updateAvailable: available };
  };
  market.showUpdateDialog = async () => { dialogs++; return result; };
  const check = (active = true) => checkGallery(Channel.AppGallery, ctx, () => active);
  assert.equal(await check(), GalleryCheck.Current);
  available = -1;
  assert.equal(await check(), GalleryCheck.Unavailable);
  available = 1;
  assert.equal(await check(false), GalleryCheck.Unavailable);
  assert.equal(dialogs, 0);
  assert.equal(await check(), GalleryCheck.DialogShown);
  result = 1;
  assert.equal(await check(), GalleryCheck.Unavailable);
  assert.equal(dialogs, 2);
  market.checkAppUpdate = async () => { throw Error('offline'); };
  assert.equal(await check(), GalleryCheck.Unavailable);
  assert.deepEqual(calls, []);
  assert.match(release.LICENSE_URL, /hiddify-app\/blob\/v6\.2\.1\/LICENSE\.md$/);
  for (const component of ['HdyAbout', 'HdyWelcome']) {
    const ui = read('settings/' + component);
    assert.doesNotMatch(ui, /t\.me\/|Telegram|上游|PRIVACY_URL|TERMS_URL/);
    assert.match(ui, /开源代码许可/);
  }
  console.log('PASS signed distribution routing, isolated feedback and native market dialog lifecycle');
}
async function lifecycle() {
  const methods = ['finishWelcome', 'checkVersion'].map(name => {
    const match = index.match(new RegExp('^  private async ' + name + '\\([\\s\\S]*?^  }', 'm'));
    return match[0];
  }).join('\n');
  let queries = 0, prompts = 0, imports = 0, saves = 0;
  const prefs = new Map([['hdyAutoUpdate', false], ['hdyBetaUpdate', false]]);
  prefs.setOrCreate = prefs.set;
  const host = load('const {copySettings,setRegionalDns,queryRelease,checkDue,Channel} = require("deps");' +
    'export class Page {\n' + methods + '\n}', { deps:{
      copySettings: o => ({...o}),
      setRegionalDns: (o, key) => {o.directDns = key === 'cn' ? 'alidns' : '1.1.1.1';},
      queryRelease: async () => {queries++;return {tag:'v1.0.1',notes:'',beta:false};},
      checkDue: release.checkDue, Channel
    }}, prefs);
  const page = Object.assign(new host.Page(), {
    active:true, visible:true, versionName:'1.0.0', storesReady:true, welcoming:true, channel:Channel.Community,
    config:{routeRegion:'cn',directDns:'alidns'}, profiles:[],
    handleSystemAction() {}, incoming() {imports++;}, text(zh) {return zh;},
    persistSettings: async value => {saves++; return saves > 1;},
    getUIContext() {return {showAlertDialog: dialog => {this.dialog = dialog; prompts++;}};}
  });
  assert.equal(await page.finishWelcome('ru','en'),false);
  assert.equal(page.welcoming,true);
  assert.equal(page.config.directDns,'alidns');
  page.profiles = [{id:'existing'}];
  assert.equal(await page.finishWelcome('ru','en'),false);
  assert.equal(saves,1);
  page.profiles = [];
  assert.equal(await page.finishWelcome('ru','en'),true);
  assert.equal(page.language,'en');
  assert.equal(imports,1);
  await page.checkVersion();
  assert.equal(queries,0);
  prefs.set('hdyAutoUpdate',true);
  for (page.channel of [Channel.AppGallery, Channel.AppTest, Channel.Unconfigured]) {
    await page.checkVersion();
    assert.equal(queries, 0);
    assert.equal(prefs.has('hdyReleaseChecked'), false);
  }
  page.channel = Channel.Community;
  await Promise.all([page.checkVersion(),page.checkVersion()]);
  assert.equal(queries,1);
  assert.equal(prompts,1);
  page.dialog.buttons[1].action();
  assert.equal(prefs.get('hdyIgnoredRelease'),'v1.0.1');
  assert.equal(prefs.get('hdyReleaseResult'),'');
  prefs.set('hdyReleaseChecked',0);
  prefs.set('hdyReleaseResult','stale');
  await page.checkVersion();
  assert.equal(prefs.get('hdyReleaseResult'),'');
  assert.equal(queries,2);
  assert.equal(prompts,1);
}
(async () => {
  await preferenceReset();
  await lifecycle();
  const stamp = 'v6.2.1@' + '9'.repeat(40);
  const about = load(read('settings/HdyAbout').split('@Component')[0],{
    './ReleaseInfo': release,
    'libhiddify.so': {default:{command: async raw => {
      assert.equal(JSON.parse(raw).op,'coreVersion');
      return JSON.stringify({code:0,document:stamp});
    }}}
  });
  assert.equal(await about.coreBuild(),stamp);
  await channelChecks();
  const [data, concurrent] = await Promise.all([delivery.queryRelease(Channel.Community, '0.1.0', false),
    delivery.queryRelease(Channel.Community, '0.1.0', false)]);
  assert.deepEqual(data, concurrent);
  assert.equal(data.tag, 'v1.10.0');
  assert.deepEqual(calls, [release.RELEASE_API, 'https://mirror.example.org/' + release.RELEASE_API]);
  assert.equal(destroyed, 2);
  console.log('PASS onboarding, motion lifecycle, release comparison, GitHub fallback, build identity, private feedback');
})().catch(error => { console.error(error); process.exitCode = 1; });
