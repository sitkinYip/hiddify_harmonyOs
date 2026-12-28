// Run in PowerShell from the repository root:
//   & .\tools\harmonyos-windows\scripts\Use-DevEco.ps1
//   node .\tools\Test-Profiles.cjs
// Transpile the actual ArkTS modules. HTTP and native parsing use synthetic
// fixtures. SQLite executes the production SQL in memory, without device data.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { DatabaseSync } = require('node:sqlite');
const { randomUUID, createHash } = require('node:crypto');
if (!process.env.DEVECO_SDK_HOME) throw Error('Run Use-DevEco.ps1 first.');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const compile = name => {
  const code = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/profiles', name + '.ets'), 'utf8');
  const js = ts.transpileModule(code, {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText;
  return new Function('exports', 'require', 'Date', 'canIUse', 'setTimeout', js);
};
const loadSubscription = compile('Subscription');
const loadProtection = compile('ProfileProtection');
const loadStore = compile('ProfileStore');
const loadFilter = compile('ProfileFilter');
const keep = {};
compile('KeepTop')(keep);
const nodeRegion = {};
compile('../components/NodeRegion')(nodeRegion);
const report = {};
compile('ProfileReport')(report);
const schedule = {};
compile('ProfileSchedule')(schedule, () => ({}), Date);
const settings = {};
const ark = {url: {URL: {parseURL: input => new URL(input)}}, util: {generateRandomUUID:randomUUID,
  TextEncoder: {create: () => ({encodeInto: s => new TextEncoder().encode(s)})}}};
const providerOptions = {};
compile('../settings/ProviderOptions')(providerOptions, () => ark, Date);
compile('../settings/SettingsStore')(settings, id => id === '@kit.ArkTS' ? ark :
  id === './ProviderOptions' ? providerOptions : {}, Date);
const overrides = {};
compile('ProfileOverrides')(overrides, id => id === '@kit.ArkTS' ? ark : settings, Date);

const url = 'https://profiles.invalid/list?token=PRIVATE_TOKEN';
const names = ['East', "West's node"];
const usage = { upload: 12, download: 34, total: 1000, expire: 2000000000 };
const response = (body, header = {}, status = 200) => ({ responseCode: status, result: body, header });
const transportError = () => { throw Error('PRIVATE_TRANSPORT ' + url); };

// Each ArkTS module instance retains its own connection cache, as in the two
// app processes. This adapter tests schema, bindings and ordering, not S3 encryption.
function fixture() {
  const db = new DatabaseSync(':memory:');
  let time = 1700000000000;
  const clock = class extends Date { static now() { return ++time; } };
  const api = { db, requests: [], pauses: [], replies: [], opens: [], liveCursors: 0, liveHttp: 0 };
  const relationalStore = {
    SecurityLevel: { S3: 3 },
    RdbPredicates: class {
      constructor(table) {
        this.table = table;
        this.conditions = [];
      }
      equalTo(col, value) {
        this.conditions.push([col, value]);
        return this;
      }
    },
    async getRdbStore(context, config) {
      api.opens.push(config);
      if (api.locked) throw Error('PRIVATE_DATABASE');
      return {
        async executeSql(sql, args = []) {
          db.prepare(sql).run(...args);
        },
        async update(values, predicates) {
          api.beforeUpdate?.();
          const setters = Object.keys(values).map(key => key + '=?').join(', ');
          const where = predicates.conditions.map(([key]) => key + '=?').join(' AND ');
          const args = predicates.conditions.map(([, value]) => value);
          return db.prepare('UPDATE ' + predicates.table + ' SET ' + setters + ' WHERE ' + where)
            .run(...Object.values(values), ...args).changes;
        },
        async queryByStep(sql, args = []) {
          const statement = db.prepare(sql);
          statement.setReturnArrays(true);
          const rows = statement.all(...args);
          let index = -1;
          api.liveCursors++;
          return {
            goToNextRow: () => ++index < rows.length,
            getString: col => rows[index][col],
            getLong: col => rows[index][col],
            close: () => api.liveCursors--
          };
        }
      };
    }
  };
  const http = {
    RequestMethod: { GET: 'GET' },
    HttpDataType: { STRING: 'STRING' },
    createHttp() {
      api.liveHttp++;
      return {
        async request(source, options) {
          api.requests.push({ source, options });
          const next = api.replies.shift();
          return typeof next === 'function' ? next() : next;
        },
        destroy: () => api.liveHttp--
      };
    }
  };
  const util = {
    generateRandomUUID: randomUUID,
    TextDecoder: { create: enc => ({ decodeToString: bytes => new TextDecoder(enc).decode(bytes) }) },
    TextEncoder: { create: () => ({ encodeInto: text => new TextEncoder().encode(text) }) },
    Base64Helper: class {
      decodeSync(text) { return Buffer.from(text, 'base64'); }
      encodeToStringSync(data) { return Buffer.from(data).toString('base64'); }
    }
  };
  const core = {
    async command(raw) {
      const command = JSON.parse(raw);
      if (command.op === 'regionSnapshot') {
        return JSON.stringify({code:0, active:2, observed:['JP','','']});
      }
      if (command.op === 'profileFetchCancel') {
        api.stopped = command.id;
        return '{"code":0}';
      }
      if (command.op === 'profileFetch' && api.nativePending) {
        api.started = command.id;
        return api.nativePending;
      }
      if (command.op === 'profileDecode' || command.op === 'profileSeal') {
        const value = command.content;
        const options = JSON.parse(command.settings || '{}');
        let share = { kind: 'plain' };
        if (value === 'henc://PRIVATE_UNSUPPORTED') {
          share = options.password === 'TEST_PASSWORD' ? { kind:'decoded', text:'PRIVATE_LOCAL' } :
            { kind: options.password ? 'wrong' : 'password' };
        } else if (value === 'henc://PRIVATE_LINK') {
          share = { kind: 'link', text:value };
        } else if (value === 'henc://PRIVATE_SEALED' || value === '{"_enc":"PRIVATE_FIELDS"}') {
          share = { kind: value.startsWith('{') ? 'fields' : 'full', text:value, unlockable:true };
        } else if (value === 'ENCODED_FIXTURE') {
          share = { kind:'decoded', text:'PRIVATE_LOCAL' };
        } else if (value === 'henc://FOREIGN') {
          share = { kind:'foreign' };
        }
        return JSON.stringify({code:0,share});
      }
      if (command.op !== 'profileFetch' || !api.fallback) throw Error('unsupported command');
      const request = JSON.parse(command.content);
      api.lastBackup = request;
      return JSON.stringify({code: 0, fetch:api.fallback});
    },
    async unlock(body, password) {
      return password === 'TEST_PASSWORD' && body.startsWith('henc://') ? 'PRIVATE_LOCAL' : '';
    },
    async digest(input) { return createHash('sha256').update(input).digest('base64'); },
    async parse(body) {
      if (body.startsWith('#!hdy-local-vpn-v1 ')) {
        const [header, ...raw] = body.split('\n');
        const rows = JSON.parse(header.slice(header.indexOf(' ') + 1));
        const parsed = JSON.parse(await this.parse(raw.join('\n')));
        for (const hint of parsed.vpn ?? []) {
          if (rows.some(row => row.key === hint.key && row.revision === hint.revision && row.username)) {
            delete hint.missing;
          }
        }
        return JSON.stringify(parsed);
      }
      if (body.startsWith('#!hdy-local-profile-filter-v1 ')) {
        const [header, raw] = body.split('\n');
        const filter = JSON.parse(header.slice(header.indexOf(' ') + 1));
        const parsed = JSON.parse(await this.parse(raw));
        const nodes = parsed.nodes.filter(n => !filter.dropNames.includes(n));
        return JSON.stringify({ ...parsed, code: nodes.length ? 0 : 13, nodes,
          filtered: parsed.nodes.length - nodes.length });
      }
      switch (body) {
        case 'http://user:pass@server.invalid:8080#Demo':
        case 'https://server.invalid:443?sni=example.invalid#Demo':
          return JSON.stringify({code:0,nodes:['Demo']});
        case 'PRIVATE_VPN':
        case 'PRIVATE_VPN_CHANGED':
          return JSON.stringify({code:0,nodes:names,vpn:[{protocol:'sstp-client',name:'local.invalid',
            key:'a'.repeat(64),revision:(body === 'PRIVATE_VPN' ? 'b' : 'c').repeat(64),missing:true}]});
        case 'PRIVATE_FLAGS': return JSON.stringify({code:0,nodes:['🇫🇷 X','A🇦🇹🇩🇪','DE'],types:['socks','vless','socks'],
          transports:['','grpc',''],security:['','reality','']});
        case 'henc://PRIVATE_SEALED':
        case '{"_enc":"PRIVATE_FIELDS"}':
        case 'PRIVATE_ORIGINAL': return JSON.stringify({ code: 0, nodes: names });
        case 'PRIVATE_UPDATED': return JSON.stringify({ code: 0, nodes: ['North', names[1]] });
        case 'PRIVATE_REPLACED': return JSON.stringify({ code: 0, nodes: ['South'] });
        case 'PRIVATE_LOCAL': return JSON.stringify({ code: 0, nodes: ['Local'] });
        case 'PRIVATE_SERVERLESS': return JSON.stringify({code:0,nodes:['Direct'],types:['direct']});
        case 'PRIVATE_EMPTY': return '{"code":13}';
        case 'PRIVATE_LOCKED': return '{"code":13,"locked":true}';
        case 'PRIVATE_PARTIAL': return JSON.stringify({ code: 0, nodes: names,
          invalid: 2, unsupported: 3, dependent: 1, filtered: 0, reason: 'transport', error: 'PRIVATE_ERROR' });
        case 'PRIVATE_DROPPED': return JSON.stringify({ code: 13, nodes: [], invalid: 0, unsupported: 2,
          dependent: 0, filtered: 0, reason: 'unsupportedScheme', detail: 'PRIVATE_DETAIL' });
        case 'PRIVATE_BROKEN': return JSON.stringify({ code: 4, nodes: [], invalid: 1, reason: 'PRIVATE_TOKEN' });
        case 'PRIVATE_MALFORMED': return JSON.stringify({ code: 0, nodes: [null], reason: 'PRIVATE_TOKEN' });
        case 'PRIVATE_INVALID': return '{"code":11,"error":"PRIVATE_REASON"}';
        case 'PRIVATE_JSON': return '{';
        default: throw Error('PRIVATE_PARSE ' + body);
      }
    }
  };
  api.process = () => {
    const protection = {};
    const subscription = {};
    const store = {};
    const filter = {};
    loadFilter(filter, () => subscription, clock);
    api.filter = filter;
    const services = {
      '@kit.AbilityKit': {}, '@kit.ArkTS': { util }, '@kit.ArkData': { relationalStore },
      '../settings/RuleFiles': { ensureRules: async () => {} },
      '../settings/ProviderOptions': providerOptions,
      '../settings/BuiltinRules': { ruleVersions: async () =>
        ({ cnRevision: api.cnRevision ?? '', adsRevision: api.adsRevision ?? '' }) },
      '../settings/SettingsStore': { ...settings, databaseName: async (ctx, name) => name,
        loadIdentity: async () => ({enabled: false, seed: ''}),
        loadSettings: async () => api.settings ?? {} },
      './ProfileSchedule': schedule,
      './ProfileProtection': protection,
      './ProfileReport': report,
      './ProfileFilter': filter,
      './KeepTop': keep,
      '../components/NodeRegion': nodeRegion,
      './ProfileIdentity': { subscriptionHwid: async () => api.testHwid ?? '' },
      './ProfileOverrides': overrides,
      '@kit.NetworkKit': { http }, 'libhiddify.so': { default: core }, './Subscription': subscription
    };
    const resolve = id => {
      if (!(id in services)) throw Error('Unexpected dependency: ' + id);
      return services[id];
    };
    loadProtection(protection, resolve, clock);
    loadSubscription(subscription, resolve, clock, undefined, (fire, ms) => {
      api.pauses.push(ms);
      queueMicrotask(fire);
    });
    loadStore(store, resolve, clock, cap => cap === 'SystemCapability.Security.CryptoFramework.MessageDigest');
    return { sub: subscription, authError: store.authError, profiles: new store.ProfileStore({ getApplicationContext: () => ({}) }) };
  };
  const ui = api.process();
  api.sub = ui.sub;
  api.ui = ui.profiles;
  api.authError = ui.authError;
  api.extension = api.process().profiles;
  return api;
}

async function check(title, fn) {
  const app = fixture();
  let timer;
  try {
    const timeout = new Promise((_, reject) => {
      timer = setTimeout(() => reject(Error('Timed out: ' + title)), 10000);
    });
    await Promise.race([fn(app), timeout]);
    assert.equal(app.liveCursors, 0, 'unclosed result set');
    assert.equal(app.liveHttp, 0, 'undestroyed HTTP client');
    assert.equal(app.requests.length, app.expectedRequests ?? 0, 'unexpected request count');
    assert.equal(app.replies.length, 0, 'unused HTTP response');
    for (const config of app.opens) {
      assert.equal(config.securityLevel, 3);
      assert.equal(config.encrypt, true);
    }
    console.log('PASS', title);
  } finally {
    clearTimeout(timer);
    app.db.close();
  }
}

async function fails(promise, expected) {
  await assert.rejects(promise, err => {
    assert.doesNotMatch(err.message, /PRIVATE_|https?:\/\//);
    assert.match(err.message, expected);
    return true;
  });
}

function persisted({ contentChanged, ...summary }) {
  return summary;
}

async function main() {
  const quota = {}, github = {}, catalog = {};
  compile('ProfileQuota')(quota);
  compile('PublicGithub')(github);
  compile('FreeProfiles')(catalog);
  const mirror = 'https://cache.example.org/gh';
  const prefix = 'https://raw.githubusercontent.com/hiddify/Android-GFW-Apps/refs/heads/master/';
  const release = 'https://api.github.com/repos/sitkinYip/hiddify_harmonyOs/releases?per_page=30';
  for (const value of [url, prefix + 'proxy_cn?private', prefix + 'direct_us', prefix + '../other',
    github.FREE_CATALOG + '?token=fake', release + '&key=fake']) {
    assert.deepEqual(github.publicUrls(value, mirror), []);
  }
  assert.deepEqual(github.publicUrls(release, mirror), [release, mirror + '/' + release]);
  for (const bad of ['http://proxy.example.org', 'https://localhost', 'https://169.254.169.254', 'https://127.1',
    'https://0x7f000001', 'https://[::1]', 'https://foo.local', mirror + '/../', mirror + '/%2f',
    mirror + '?secret', mirror + '#tag', 'https://user:pass@public.example.org', 'https://proxy.example.org:65536']) {
    assert.equal(github.githubMirror(bad), '');
    assert.equal(github.publicUrls(github.FREE_CATALOG, bad).length, 2);
  }
  for (const target of [github.FREE_CATALOG, prefix + 'proxy_cn', prefix + 'direct_ir']) {
    const list = github.publicUrls(target, mirror + '/');
    assert.deepEqual([list[0], list[2]], [target, mirror + '/' + target]);
    assert.match(list[1], /^https:\/\/cdn\.jsdelivr\.net\/gh\/hiddify\//);
  }
  const entry = {region:['CN'], title:{en:'Demo', zh:'演示'}, tags:{en:['Test']}, sublink:'https://sub.example.org/path'};
  const features = ['fragment', 'warp_over_proxies', 'psiphon_over_proxies'];
  const data = JSON.stringify({profiles:[null, {...entry,needed_features:features}, {...entry, region:[]},
    {...entry,region:['ir']}, {...entry,needed_features:['unknown']}, {...entry,sublink:'https://127.0.0.1/secret'},
    {...entry,sublink:'https://user:pass@example.org/'}, {...entry,sublink:'http://sub.example.org/config'}]});
  const cn = catalog.freeProfiles(data, 'cn');
  assert.equal(cn.length, 2);
  assert.equal(catalog.freeProfiles(data, 'other').length, 1);
  assert.equal(cn[0].title,'演示');
  assert.equal(cn[0].origin,'sub.example.org');
  assert.equal(cn[0].description,'Test');
  assert.equal(catalog.catalogOptions(cn[0].features), 'Psiphon 链式代理、TLS 分片');
  assert.equal(catalog.reviewedEntry(cn[0], ''), undefined);
  assert.equal(catalog.reviewedEntry(cn[0], 'warp'), undefined);
  assert.deepEqual(catalog.reviewedEntry(cn[0], 'psiphon').features, ['fragment', 'psiphon']);
  assert.deepEqual(catalog.reviewedEntry(cn[1], '').features, []);
  for (const id of ['psiphon','warp']) {
    assert.equal(catalog.freeProfiles(JSON.stringify({profiles:[{...entry,needed_features:[id]}]}), 'cn').length, 0);
    const requested = [id + '_over_proxies'];
    const raw = overrides.acceptedHints(undefined, undefined, requested);
    assert.ok(!raw.enabled.includes('chain'));
    const legacy = overrides.storedProfileHints({chain:id, enabled:['chain'], catalog:requested});
    assert.equal(legacy.chain, id);
    assert.ok(!legacy.enabled.includes('chain'));
    assert.ok(!overrides.acceptedHints(undefined, legacy).enabled.includes('chain'));
    const item = catalog.freeProfiles(JSON.stringify({profiles:[{...entry,needed_features:requested}]}), 'cn')[0];
    const confirmed = overrides.acceptedHints(undefined, legacy, catalog.reviewedEntry(item,id).features);
    assert.equal(confirmed.chain,id);
    assert.deepEqual(confirmed.enabled,['chain']);
    const runtime = settings.defaultSettings();
    overrides.applyProfileHints(runtime, confirmed);
    assert.equal(runtime.chainConsent,id);
    assert.equal(runtime.chainMode,id);
  }
  // Exercise the real dialog callbacks without mounting ArkUI or reading a catalog online.
  const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/components/HdyImportOptions.ets'), 'utf8');
  const methods = source.slice(source.indexOf('  private accept('), source.indexOf('  @Builder'));
  const Review = new Function('catalogProvider', 'catalogOptions', 'reviewedEntry',
    ts.transpileModule('class Review {' + methods + '}',
      {compilerOptions:{ target:ts.ScriptTarget.ES2021 }}).outputText + '\nreturn Review;')(
        catalog.catalogProvider, catalog.catalogOptions, catalog.reviewedEntry);
  const review = Object.assign(new Review(), { expanded:true, pending:-1, entries:cn });
  const granted = [];
  let dialog;
  review.getUIContext = () => ({showAlertDialog:value=>{dialog=value;}});
  review.onFree = item => granted.push(item.features);
  review.review(cn[0],0);
  dialog.primaryButton.action();
  assert.equal(review.pending,-1);
  review.review(cn[0],0);
  dialog.secondaryButton.action();
  assert.equal(review.pending,0);
  assert.deepEqual(granted,[]);
  review.accept(cn[0],'warp');
  assert.deepEqual(granted,[]);
  review.accept(cn[0],'psiphon');
  assert.deepEqual(granted,[['fragment','psiphon']]);
  assert.equal(review.pending,-1);
  console.log('PASS public GitHub URL allowlist, fallback, region filtering and separate provider consent');
  await check('quota precedence, decimals, unlimited vs missing data, date limits and relative times', async app => {
    const stamp = 1700000000000;
    const read = app.sub.readUsage;
    assert.equal(quota.quotaStatus(read(''), stamp), '');
    assert.equal(quota.quotaStatus(read('total=0'), stamp), '长期有效');
    assert.equal(quota.quotaStatus(read('total=5.2; upload=4.5; download=1.95'),stamp),'流量已用尽');
    assert.equal(quota.quotaStatus(read('total=5;download=5;expire=1699999999'),stamp),'已过期');
    assert.equal(quota.quotaStatus(read('total=5;expire=' + (1700000000 + 365 * 86400)),stamp),'剩余 365 天');
    assert.equal(quota.quotaStatus(read('total=5;expire=' + (1700000000 + 366 * 86400)),stamp),'长期有效');
    assert.equal(quota.noQuotaLimit(read('total=' + (10 * 2**40))),false);
    assert.equal(quota.noQuotaLimit(read('total=' + (10 * 2**40 + 1))),true);
    assert.equal(quota.quotaStatus(read('expire=1700000000000;total=-5'),stamp),'');
    assert.equal(quota.updatedAgo(stamp - 2 * 3600000, stamp),'2 小时前');
  });
  await check('catalog choices survive refresh but cannot re-enable disabled features', async app => {
    app.expectedRequests = 3;
    app.replies.push(response('PRIVATE_ORIGINAL'), response('PRIVATE_UPDATED'), response('PRIVATE_ORIGINAL'));
    const initial = await app.ui.importProfile(url,'Demo','',false,undefined,'',true,undefined,12,
      catalog.reviewedEntry(cn[0], 'psiphon').features);
    assert.equal(initial.intervalHours,12);
    const renewed = await app.ui.refresh(initial.id);
    assert.equal(renewed.hints.chain,'psiphon');
    assert.deepEqual(renewed.hints.enabled.sort(), ['chain','fragment']);
    const options = JSON.parse(await app.ui.nativeSettings(await app.ui.active(), settings.defaultSettings()));
    assert.equal(options.tlsFragment,true);
    assert.equal(options.chainMode,'psiphon');
    await app.ui.edit(initial.id, 'Demo', 'PRIVATE_UPDATED', 12, renewed.updatedAt, undefined, undefined, []);
    assert.deepEqual((await app.ui.refresh(initial.id)).hints.enabled, []);
  });
  await check('cancel HTTP import and retry without stale insert, status mutation or credential leaks', async app => {
    app.expectedRequests = 3;
    const logs = [], late = Promise.withResolvers();
    const job = new app.sub.SubscriptionJob(status => logs.push(status));
    app.replies.push(response('', {}, 503), late.promise);
    const importing = app.ui.importProfile(url, 'Demo', '', false, undefined, '', true, job, -1);
    await new Promise(resolve => setImmediate(resolve));
    assert.ok(logs.some(line => /第 1 次重试/.test(line)));
    assert.doesNotMatch(logs.join(),/PRIVATE_|https?:/);
    job.cancel();
    await fails(importing, /取消/);
    late.resolve(response('PRIVATE_UPDATED'));
    await new Promise(resolve => setImmediate(resolve));
    assert.equal((await app.ui.list()).length, 0);
    app.replies.push(response('PRIVATE_ORIGINAL'));
    const again = await app.ui.importProfile(url, 'Demo', '', false, undefined, '', true, undefined, -1);
    assert.equal(again.intervalHours,-1);
  });
  await check('cancel native fallback by unique ID and ignore a successful late reply', async app => {
    app.expectedRequests = 2;
    app.replies.push(response('PRIVATE_ORIGINAL'), transportError);
    const existing = await app.ui.importProfile(url, 'Demo');
    const job = new app.sub.SubscriptionJob(() => {});
    const late = Promise.withResolvers();
    app.nativePending = late.promise;
    const update = app.ui.refresh(existing.id, '', undefined, undefined, job);
    await new Promise(resolve => setImmediate(resolve));
    assert.ok(app.started);
    job.cancel();
    await fails(update, /取消/);
    assert.equal(app.started, app.stopped);
    late.resolve(JSON.stringify({code:0, fetch:{status:200, body:'PRIVATE_UPDATED', header:{}}}));
    await new Promise(resolve => setImmediate(resolve));
    const [after] = await app.ui.list();
    assert.deepEqual(after.nodes,existing.nodes);
    assert.equal(after.updatedAt,existing.updatedAt);
    assert.equal(after.lastFailure,'');
  });
  await check('direct mode needs consent, cannot replace a proxy or run with kill switch or a chain', async app => {
    app.expectedRequests = 2;
    app.replies.push(response('PRIVATE_ORIGINAL'), response('PRIVATE_SERVERLESS'));
    const before = await app.ui.importProfile(url,'Demo');
    await fails(app.ui.refresh(before.id), /单独导入/);
    assert.deepEqual((await app.ui.active()).nodes, names);
    await fails(app.ui.importProfile('PRIVATE_SERVERLESS', 'Direct'), /未同意/);
    const added = await app.ui.importProfile('PRIVATE_SERVERLESS','D','',false,undefined,'',false,
      undefined,undefined,undefined,async () => true);
    assert.equal(added.serverless, true);
    const active = await app.ui.active();
    assert.equal(active.serverless, true);
    const defaults = settings.defaultSettings();
    assert.equal(JSON.parse(await app.ui.nativeSettings(active, defaults)).serverless, true);
    await fails(app.ui.nativeSettings(active,{...defaults, killSwitch:true}), /断网保护/);
    await fails(app.ui.nativeSettings(active,{...defaults, chainStatus:'extra_security'}), /链式代理/);
  });
  await check('manual node history and clearing speeds are isolated from profiles and pings', async app => {
    const current = await app.ui.importProfile('PRIVATE_ORIGINAL', 'Current');
    const other = await app.ui.importProfile('PRIVATE_UPDATED', 'Other');
    await app.ui.select(current.id, names[1]);
    const restarted = app.process().profiles;
    const history = await restarted.nodeHistory(current);
    assert.equal(history[0],0);
    assert.ok(history[1] > 0);
    assert.ok((await restarted.nodeHistory(other)).every(t => t === 0));
    const values = {delays:[11,99],downloads:[1234,5000],uploads:[1800,3000]};
    await restarted.remember(current, values, 'local');
    await restarted.remember(other, values, 'local');
    await restarted.clearSpeeds(current);
    assert.deepEqual(await app.ui.measurements(current.id,current.updatedAt,'local'),
      {delays:values.delays,uploads:[],downloads:[]});
    assert.deepEqual(await app.ui.measurements(other.id,other.updatedAt,'local'),values);
    assert.deepEqual(await app.ui.nodeHistory(current),history);
    await app.ui.select(other.id, other.nodes[1]);
    assert.ok((await restarted.nodeHistory(other))[1] > 0);
    await app.ui.clearNodeHistory();
    assert.ok((await restarted.nodeHistory(current)).every(t => t === 0));
    assert.ok((await restarted.nodeHistory(other)).every(t => t === 0));
    await app.ui.select(current.id, names[1]);
    assert.equal((await restarted.active()).selected,names[1]);
    await app.ui.select(current.id,names[0]);
    await app.ui.remove(current.id);
    assert.equal(app.db.prepare('SELECT count(*) AS n FROM node_history').get().n,0);
    assert.equal((await restarted.active()).id,other.id);
  });
  await check('save only the chosen node as a local copy without changing the active subscription', async app => {
    const source = await app.ui.importProfile('PRIVATE_ORIGINAL', 'Primary');
    const node = source.nodes[1];
    const saved = await app.ui.saveLocalNode(source, node, 'PRIVATE_ORIGINAL');
    assert.equal(saved.remote, false);
    assert.equal(saved.selected, node);
    assert.equal((await app.extension.active()).id, source.id);
    assert.equal((await app.ui.detail(saved.id)).source, '');
    await assert.rejects(app.ui.saveLocalNode(source, node, 'henc://PRIVATE_SEALED'));
    await assert.rejects(app.ui.saveLocalNode({...source, updatedAt: 0}, node, 'PRIVATE_ORIGINAL'));
    assert.equal((await app.ui.list()).length, 2);
  });
  await check('Auto regions use labels offline and only reuse exits for the same live profile revision', async app => {
    await app.ui.importProfile('PRIVATE_FLAGS', 'Synthetic');
    const p = await app.extension.active();
    const policy = {...settings.defaultSettings(),autoRegions:['JP','FR'],preferSameRegion:true};
    const initial = JSON.parse(await app.extension.nativeSettings(p,policy));
    assert.equal(initial.keepTop.regions[0], 'FR');
    assert.equal(initial.keepTop.regions[2], 'DE');
    assert.equal(initial.keepTop.observed,undefined);
    const key = p.id + '/' + p.updatedAt;
    assert.equal(JSON.parse(await app.extension.nativeSettings(p,policy,'',1)).bestIndex,1);
    const restored = JSON.parse(await app.extension.nativeSettings(p,policy,'',1,'JP'));
    assert.deepEqual(restored.keepTop.observed,['','JP','']);
    assert.equal(restored.resumeRegion,true);
    assert.equal(await app.extension.nativeSettings(p,policy,'',p.nodes.length),JSON.stringify(initial));
    const live = JSON.parse(await app.extension.nativeSettings(p,policy,key));
    assert.deepEqual(live.keepTop.observed,['JP','','']);
    assert.equal(live.bestIndex,2);
    assert.equal((await app.extension.nativeSettings(p,policy,key+'0')),JSON.stringify(initial));
    assert.equal(JSON.parse(await app.extension.nativeSettings(p,settings.defaultSettings(),key)).keepTop.observed,undefined);
  });
  await check('Keep Top cannot leave selected node outside hand or kind filters; refresh falls back safely', async app => {
    const original = await app.ui.importProfile('PRIVATE_FLAGS', 'Synthetic');
    const kinds = await app.ui.keepKinds(original);
    await app.ui.select(original.id, original.nodes[0]);
    const edit = keep.keepSettings();
    edit.security = ['reality'];
    edit.tags = [original.nodes[2]];
    await app.ui.saveKeep(original, edit);
    const next = (await app.ui.list())[0];
    assert.equal(next.selected, original.nodes[2]);
    assert.deepEqual(await app.ui.keepExcluded(next), [0,1]);
    edit.tags = ['VANISHED'];
    assert.equal(keep.chosenMember(next.nodes,kinds,edit,next.selected), next.nodes[1]);
    await app.ui.saveKeep(next, edit);
    assert.deepEqual(await app.ui.keepExcluded((await app.ui.list())[0]), [0,2]);
    assert.equal((await app.extension.active()).selected, original.nodes[1]);
    edit.security = ['none'];
    assert.equal(keep.chosenMember(next.nodes,kinds,edit,next.selected), next.selected);
    assert.deepEqual([1,5,30].map(keep.firstFoundCount), [4,20,60]);
    assert.deepEqual(keep.keepChoices(['US','GB','DE','GB'], ['JP'], true).map(c=>c.key), ['GB','DE','US','JP']);
  });
  await check('Keep Top default, header, per-profile override, stale write, cached pings and reset', async app => {
    app.expectedRequests = 2;
    app.replies.push(response('PRIVATE_FLAGS', {'Keep-Top': ' 12 '}), response('PRIVATE_FLAGS', {'keep-top':'-1'}));
    assert.equal(keep.keepSettings().count,5);
    assert.equal(keep.keepHeader('12.0'), undefined);
    assert.equal(keep.keepHeader('-2'), undefined);
    assert.equal((await app.sub.readSubscription('# keep-top: 7\nsocks://sample')).keepHeader, 7);
    const p = await app.ui.importProfile(url, 'Synthetic');
    assert.equal(p.keepHeader, 12);
    assert.equal((await app.extension.active()).keepTop.count, 12);
    const kinds = await app.ui.keepKinds(p);
    assert.deepEqual(kinds.security, ['', 'reality', '']);
    const edit = keep.keepSettings(p.keepTop, p.keepHeader);
    Object.assign(edit, {count:2,follow:false,firstFound:true,security:['reality'],protocols:['vless'],
      countries:['FR'],pinned:[p.nodes[1]],maxPing:300});
    assert.equal(keep.keepCount(kinds, edit), 1);
    await app.ui.remember(p, {delays:[13,-1,0],downloads:[],uploads:[]});
    await app.ui.saveKeep(p, edit);
    const existing = (await app.ui.list())[0];
    assert.equal(existing.updatedAt, p.updatedAt);
    assert.deepEqual(existing.keepTop, edit);
    await fails(app.ui.saveKeep(p, keep.keepSettings()), /重新打开/);
    const current = await app.extension.active();
    const runtime = JSON.parse(await app.extension.nativeSettings(current, {}));
    assert.deepEqual(runtime.keepTop.delays, [13,-1,0]);
    assert.equal(runtime.keepTop.regions[0], 'FR');
    assert.equal(runtime.keepTop.regions[2], 'DE');
    const changed = JSON.parse(await app.extension.nativeSettings(current, {tlsFragment:true}));
    assert.equal(changed.keepTop.delays, undefined);
    const refreshed = await app.ui.refresh(p.id);
    assert.deepEqual(refreshed.keepTop, edit);
    assert.equal(refreshed.keepHeader, -1);
    await app.ui.saveKeep(refreshed, keep.keepSettings());
    assert.equal((await app.ui.list())[0].keepTop, undefined);
    assert.equal((await app.extension.active()).keepTop.count, -1);
  });
  await check('kill switch region override applies to both the runtime and its measurement key only', async app => {
    await app.ui.importProfile('PRIVATE_LOCAL', '');
    const active = await app.extension.active();
    const saved = { ...settings.defaultSettings(), cnDirect: true, bypassLan: true, killSwitch: true };
    app.settings = saved;
    const keep = { ...saved, killSwitchCustomRouting: true };
    const blocked = JSON.parse(await app.extension.nativeSettings(active, saved));
    assert.equal(blocked.cnDirect, false);
    assert.equal(blocked.bypassLan, true);
    assert.equal(saved.cnDirect, true);
    assert.equal(JSON.parse(await app.ui.nativeSettings(active, keep)).cnDirect, true);
    assert.equal(await app.extension.measurementKey(), await app.ui.measurementKey({ ...saved, cnDirect: false }));
    assert.notEqual(await app.ui.measurementKey(keep), await app.extension.measurementKey());
    assert.equal(await app.ui.measurementKey(keep), await app.ui.measurementKey({ ...saved, killSwitch: false }));
  });
  await check('partial import counts stay attached to accepted revisions, never the rejected body or raw error', async app => {
    app.expectedRequests = 4;
    app.replies.push(response('PRIVATE_PARTIAL'), response('PRIVATE_DROPPED'),
      response('PRIVATE_BROKEN'), response('PRIVATE_ORIGINAL'));
    const imported = await app.ui.importProfile(url, 'Test');
    const expected = { invalid: 2, unsupported: 3, dependent: 1, filtered: 0, reason: 'transport' };
    assert.deepEqual(imported.omissions, expected);
    assert.deepEqual((await app.process().profiles.list())[0].omissions, expected);
    await app.ui.pin(imported.id, true);
    const filter = { ...app.filter.emptyFilter(), dropNames: ['East'] };
    await app.ui.edit(imported.id, 'Test', 'PRIVATE_PARTIAL', 1, imported.updatedAt, undefined, filter);
    const edited = (await app.ui.list())[0];
    assert.deepEqual(edited.omissions, { ...expected, filtered: 1 });
    assert.deepEqual(edited.nodes, [names[1]]);
    const original = await app.extension.active();
    await fails(app.ui.refresh(imported.id), /跳过 2 个.*协议/);
    const stale = (await app.ui.list())[0];
    assert.doesNotMatch(stale.lastFailure, /筛选/);
    assert.deepEqual(stale.omissions, edited.omissions);
    assert.equal(stale.updatedAt, edited.updatedAt);
    await fails(app.ui.refresh(imported.id), /无法解析/);
    assert.deepEqual(await app.extension.active(), original);
    assert.doesNotMatch(JSON.stringify(await app.ui.list()), /PRIVATE_|https?:\/\//);
    await fails(app.ui.edit(imported.id, 'Test', 'PRIVATE_DROPPED', 1, edited.updatedAt), /跳过 2/);
    assert.deepEqual(await app.extension.active(), original);
    const fresh = await app.ui.refresh(imported.id);
    assert.deepEqual(fresh.omissions, { invalid: 0, unsupported: 0, dependent: 0, filtered: 1 });
    await app.ui.edit(imported.id, 'Test', 'PRIVATE_ORIGINAL', 1, fresh.updatedAt, undefined, app.filter.emptyFilter());
    assert.equal((await app.process().profiles.list())[0].omissions, undefined);
    await fails(app.ui.importProfile('PRIVATE_MALFORMED', 'Invalid'), /解析/);
    assert.equal((await app.ui.list()).length, 1);
  });
  await check('multi-node imports start on auto except with a provider exit, manual choices survive refresh', async app => {
    app.expectedRequests = 2;
    app.replies.push(response('PRIVATE_ORIGINAL'), response('PRIVATE_UPDATED'));
    const first = await app.ui.importProfile(url, '');
    assert.equal(first.selected, '#hdy-auto#');
    await app.ui.select(first.id, names[1], '#hdy-auto#');
    assert.equal((await app.ui.refresh(first.id)).selected, names[1]);
    await fails(app.ui.select(first.id, '#hdy-auto#', names[0]), /失效/);
    app.settings = {chainStatus:'extra_security',chainMode:'warp'};
    const fixed = await app.ui.importProfile('PRIVATE_ORIGINAL', '');
    assert.equal(fixed.selected, '#hdy-auto#');
    await fails(app.ui.select(first.id, '#hdy-auto#', names[1]), /失效/);
    assert.equal((await app.extension.active()).id, fixed.id);
    app.settings = {};
    assert.equal((await app.ui.importProfile('PRIVATE_LOCAL', '')).selected, 'Local');
  });
  await check('balancer algorithms partition samples and only core options cross the bridge', async app => {
    await app.ui.importProfile('PRIVATE_ORIGINAL', '');
    const base = {autoMode:'spread',balancerStrategy:'consistent-hashing',intervalSec:60,intervalCustom:true};
    const options = JSON.parse(await app.extension.nativeSettings(await app.extension.active(), base));
    assert.equal(options.balancerStrategy, 'consistent-hashing');
    assert.equal(options.intervalSec, 60);
    assert.equal('intervalCustom' in options, false);
    const key = await app.ui.measurementKey(base);
    assert.ok(key);
    assert.notEqual(key, await app.ui.measurementKey({...base,balancerStrategy:'round-robin'}));
    assert.equal(key, await app.ui.measurementKey({...base,intervalCustom:false}));
  });
  await check('profile filters persist, validate before commit, survive refresh and never leak to export', async app => {
    app.expectedRequests = 3;
    app.replies.push(response('PRIVATE_ORIGINAL'), response('PRIVATE_UPDATED'), response('PRIVATE_REPLACED'));
    const p = await app.ui.importProfile(url, 'Test');
    await app.ui.select(p.id, names[0]);
    const rule = { ...app.filter.emptyFilter(), dropNames: [' East ', 'East', 'North', 'South'] };
    await app.ui.edit(p.id, p.name, 'PRIVATE_ORIGINAL', 4, p.updatedAt, undefined, rule);
    const [edited] = await app.ui.list();
    assert.deepEqual(edited.filter.dropNames, ['East','North','South']);
    assert.ok(edited.updatedAt > p.updatedAt);
    assert.equal(edited.selected, names[1]);
    const active = await app.extension.active();
    assert.deepEqual(active.nodes, [names[1]]);
    assert.ok(active.content.startsWith('#!hdy-local-profile-filter-v1 '));
    assert.equal((await app.ui.detail(p.id)).content, 'PRIVATE_ORIGINAL');
    const refreshed = await app.process().profiles.refresh(p.id);
    assert.deepEqual(refreshed.nodes, [names[1]]);
    await fails(app.ui.refresh(p.id), /筛选后没有/);
    assert.equal((await app.ui.detail(p.id)).content, 'PRIVATE_UPDATED');
    const main = await app.ui.importProfile('PRIVATE_LOCAL','Main');
    const options = await app.extension.nativeSettings(await app.extension.active(),
      {chainStatus:'extra_security',chainProfileId:p.id,chainNode:names[1]});
    assert.equal(JSON.parse(options).chainContent, active.content.replace('PRIVATE_ORIGINAL', 'PRIVATE_UPDATED'));
    await app.ui.edit(p.id, p.name, 'PRIVATE_UPDATED', 4, refreshed.updatedAt, undefined, app.filter.emptyFilter());
    const [first, second] = await app.ui.list();
    assert.equal(first.id, main.id);
    assert.deepEqual(second.nodes, ['North', names[1]]);
    assert.equal(second.filter, undefined);
  });

  await check('unfiltered choices use actual flags, filters are bounded, reserved headers rejected', async app => {
    const f = app.filter;
    const p = await app.ui.importProfile('PRIVATE_FLAGS', 'Flags');
    assert.deepEqual(await app.ui.filterOptions(p.id), {protocols:['socks','vless'],countries:['AT','FR']});
    const copy = await app.ui.importProfile('PRIVATE_FLAGS', '', '', true);
    assert.equal(copy.name, 'Flags · 副本');
    assert.throws(() => f.normalizedFilter({ ...f.emptyFilter(), keepNames: ['x'.repeat(129)] }), /128/);
    assert.throws(() => f.normalizedFilter({ ...f.emptyFilter(), dropCountries: ['\n#FR'] }), /筛选/);
    await fails(app.ui.importProfile('#!hdy-local-profile-filter-v1 {}\nPRIVATE_FLAGS',''), /保留/);
    await fails(app.ui.importProfile('#!hdy-local-vpn-v1 []\nPRIVATE_FLAGS',''), /保留/);
    assert.equal((await app.ui.list()).length, 2);
  });

  await check('endpoint login, trust pin, stale dialog, subscription refresh and export isolation', async app => {
    app.expectedRequests = 3;
    app.replies.push(response('PRIVATE_VPN'), response('PRIVATE_VPN'), response('PRIVATE_VPN_CHANGED'));
    const profile = await app.ui.importProfile(url, 'VPN');
    await app.ui.select(profile.id, names[1]);
    const prompt = await app.ui.vpnPrompt(profile.id);
    assert.equal(prompt.name, 'local.invalid');
    assert.equal(prompt.protocol, 'sstp-client');
    await fails(app.ui.saveVpnLogin(prompt, '', 'secret'), /凭据/);
    await app.ui.saveVpnLogin(prompt, 'PRIVATE_LOGIN', 'PRIVATE_SECRET');
    await fails(app.ui.saveVpnLogin(prompt, 'user', 'other'), /配置已更新/);
    assert.equal(await app.ui.vpnPrompt(profile.id), undefined);
    const failed = {key:prompt.key,profile:profile.id,protocol:prompt.protocol,changed:true,fingerprint:'bad'};
    assert.equal(await app.ui.vpnPrompt(profile.id, failed), undefined);
    failed.fingerprint = 'FC:'.repeat(31) + 'FC';
    assert.equal(await app.ui.vpnPrompt(profile.id, {...failed,profile:randomUUID()}), undefined);
    assert.equal(await app.ui.vpnPrompt(profile.id, {...failed,profile:undefined}), undefined);
    const options = await app.extension.nativeSettings(await app.extension.active(), {chainStatus:'off'});
    assert.equal(JSON.parse(options).mainProfileId, profile.id);
    const trust = await app.ui.vpnPrompt(profile.id, failed);
    assert.ok(trust.changed);
    await app.ui.saveVpnLogin(trust, '', '');
    const same = await app.ui.refresh(profile.id);
    assert.equal(same.selected, names[1]);
    const current = await app.extension.active();
    assert.equal(current.hasVpnLogin, true);
    assert.ok(current.content.includes('PRIVATE_SECRET') && current.content.includes(failed.fingerprint));
    for (const view of [same, await app.ui.detail(profile.id), await app.ui.list(), app.requests]) {
      assert.doesNotMatch(JSON.stringify(view), /PRIVATE_(LOGIN|SECRET)|FC:FC:FC/);
    }
    const changed = await app.ui.refresh(profile.id);
    assert.equal(changed.selected, names[1]);
    assert.equal(changed.needsLogin, true);
    assert.equal((await app.extension.active()).content, 'PRIVATE_VPN_CHANGED');
  });

  await check('8 MiB is measured in UTF-8 bytes for pasted and downloaded data', async app => {
    const atLimit = '🛰'.repeat(2 * 1024 * 1024);
    const overLimit = '节'.repeat(Math.ceil(8 * 1024 * 1024 / 3));
    assert.equal(Buffer.byteLength(atLimit), 8 * 1024 * 1024);
    assert.equal((await app.sub.readSubscription(atLimit)).content.length, atLimit.length);
    await fails(app.sub.readSubscription(overLimit), /8 MB/);
    app.expectedRequests = 1;
    app.replies.push(response(overLimit));
    await fails(app.sub.readSubscription(url), /8 MB/);
  });

  await check('usage headers, import links and local validation', async ({ sub }) => {
    assert.deepEqual(sub.readUsage(' Upload=12; DOWNLOAD=34; total=1000; expire=2000000000; other=9'), usage);
    assert.deepEqual(sub.readUsage('upload=-1; download=1.1; total=9007199254740992; expire=bad'),
      { upload: 0, download: 1, total: 0, expire: 0 });
    assert.deepEqual(sub.readUsage('upload=0.9;download=1.8;total=0;expire=7'),
      { upload: 0, download: 1, total: 0, expire: 0, unlimited: true });
    assert.equal(sub.readUsage('').unlimited, undefined);
    for (const verb of ['import', 'install-config']) {
      assert.equal(sub.unwrapImport(' hiddify://' + verb + '/' + encodeURIComponent(url) + ' '), url);
    }
    await fails(sub.readSubscription(' '), /请填写/);
    await fails(sub.readSubscription('a\0b'), /请填写/);
    await fails(sub.readSubscription('a'.repeat(8 * 1024 * 1024 + 1)), /8 MB/);
    await fails(sub.readSubscription('https%3A%2F%2Fbad%'), /格式/);
    await fails(sub.readSubscription('https://user:PRIVATE_PASS@profiles.invalid'), /检查订阅链接/);
  });

  await check('single HTTP proxy and subscription distinction, no credential probing', async app => {
    const ambiguous = 'https://server.invalid:443?sni=example.invalid#Demo';
    const credentials = 'http://user:pass@server.invalid:8080#Demo';
    for (const link of [credentials, ambiguous, 'http://h:80/', 'https://[2001:db8::1]:443/?allow-insecure=0']) {
      assert.ok(app.sub.mayBeHttpProxy(link));
    }
    for (const link of ['https://h', 'http://h:0', 'http://h:80/path', 'https://h:443?token=X',
      'https://h:65536', 'https://h:443?tls=1&key=X', 'https://h:77?%ZZ']) {
      assert.equal(app.sub.mayBeHttpProxy(link), false);
    }
    assert.equal((await app.ui.importProfile(credentials, '')).remote, false);
    assert.equal(app.requests.length, 0);
    app.expectedRequests = 7;
    app.replies.push(response('', {}, 407),response('', {}, 407),response('', {}, 403),
      response('<html>login</html>'),response('PRIVATE_ORIGINAL'),response('', {}, 407),response(''));
    const proxy = await app.ui.importProfile(ambiguous, '');
    assert.equal(proxy.remote, false);
    assert.match(proxy.downloadNotice, /HTTP 代理/);
    await app.ui.edit(proxy.id, 'Proxy', ambiguous, -1, proxy.updatedAt);
    await fails(app.ui.importProfile(ambiguous, '', '', false, undefined, undefined, true), /HTTP 407/);
    await fails(app.ui.importProfile(ambiguous, ''), /HTTP 403/);
    await fails(app.ui.importProfile(ambiguous, ''), /网页/);
    const sub = await app.ui.importProfile(ambiguous, '');
    assert.equal(sub.remote, true);
    await fails(app.ui.refresh(sub.id), /HTTP 407/);
    await fails(app.ui.importProfile(ambiguous, ''), /有效内容/);
    assert.equal((await app.ui.detail(sub.id)).content, 'PRIVATE_ORIGINAL');
  });

  await check('core fallback and provider metadata reach the same validated profile path', async app => {
    app.expectedRequests = 3;
    app.replies.push(transportError, transportError, transportError);
    const test = 'https://check.invalid/204';
    app.fallback = {status:200, problem:0, body:'PRIVATE_ORIGINAL', via:'fragment',
      header:{'connection-test-url':test, 'fragment':'tlshello,4-6,1-4', 'block-quic':'false'}};
    const sub = await app.sub.readSubscription(url);
    assert.equal(sub.hints.test, test);
    assert.equal(sub.hints.quicOff, true);
    assert.equal(sub.hints.size, '4-6');
    assert.equal(sub.downloadNotice, '已用分片连接下载');
    assert.equal(app.lastBackup.source, url);
    assert.equal(app.lastBackup.auth, '');
    app.fallback = {status:0, problem:2};
    await fails(app.ui.importProfile('https://server.invalid:443?sni=example.invalid#Demo', ''), /域名/);
    app.fallback = {status:401, problem:0, header:{'www-authenticate':'Basic realm="local"'}};
    await fails(app.ui.importProfile(url, ''), /用户名和密码/);
    assert.equal((await app.ui.list()).length, 0);
  });

  await check('subscription grants follow the exact destination and stay scoped to the session', async app => {
    const headers = {'connection-test-url':'https://test.invalid/old', 'ipinfo-url':'https://geo.invalid/old',
      'extra-security':'warp', fragment:'tlshello,4-8,2-4', 'block-quic':'false'};
    app.expectedRequests = 2;
    app.replies.push(response('PRIVATE_ORIGINAL', headers),
      response('PRIVATE_UPDATED', {...headers, 'connection-test-url':'https://test.invalid/new',
        'ipinfo-url':'https://geo.invalid/new', 'extra-security':'psiphon'}));
    const p = await app.ui.importProfile(url, 'Sample');
    const cfg = app.settings = settings.defaultSettings();
    const before = JSON.stringify(cfg);
    const runtime = async () => JSON.parse(await app.extension.nativeSettings(await app.extension.active(), cfg));
    assert.equal((await runtime()).ipInfoUrl, undefined);
    const save = () => app.ui.edit(p.id, p.name, 'PRIVATE_ORIGINAL', p.intervalHours, p.updatedAt,
      undefined, undefined, ['test','ip','chain','fragment','quic']);
    await save();
    assert.equal((await app.ui.active()).selected, '#hdy-auto#');
    const live = await runtime();
    assert.equal(live.ipInfoUrl, headers['ipinfo-url']);
    assert.equal(live.testUrl, headers['connection-test-url']);
    assert.equal(live.blockQuic, false);
    assert.equal(live.tlsFragmentSize, '4-8');
    assert.equal(live.chainStatus, 'extra_security');
    assert.equal(live.chainMode, 'warp_auto');
    assert.equal(JSON.stringify(cfg), before);
    const refreshed = await app.ui.refresh(p.id);
    assert.deepEqual(refreshed.hints.enabled, ['fragment','quic']);
    assert.equal((await runtime()).ipInfoUrl, undefined);
    assert.equal(overrides.subscriptionOrigin('https://example.invalid:9443/a?token=private'),
      'https://example.invalid:9443');
    assert.equal(overrides.subscriptionOrigin('https://user@example.invalid/'), '');
    assert.equal(overrides.parseProfileHints({'ipinfo-url':'http://geo.invalid/', fragment:'tlshello,9999,10'}), undefined);
  });

  await check('stale cleanup cannot delete the active profile, a chain hop or newer data', async app => {
    app.expectedRequests = 3;
    app.replies.push(...Array.from({length:3}, () => response('PRIVATE_ORIGINAL')));
    for (const suffix of ['A','B','C']) await app.ui.importProfile(url + suffix, suffix);
    app.db.exec("UPDATE profiles SET usage=json_set(usage,'$.failedSince',1) WHERE remote=1");
    const [active, other, stale] = await app.ui.list();
    app.settings = {chainProfileId:other.id};
    await fails(app.ui.removeFailed([active]), /配置已更新/);
    await fails(app.ui.removeFailed([other]), /配置已更新/);
    await fails(app.ui.removeFailed([{...stale, updatedAt:0}]), /配置已更新/);
    assert.equal((await app.ui.list()).length, 3);
    await app.ui.removeFailed([stale]);
    assert.deepEqual((await app.ui.list()).map(p => p.id), [active.id, other.id]);
  });

  await check('download options, header precedence, fragment and host fallback', async app => {
    app.expectedRequests = 3;
    app.replies.push(response('  PRIVATE_ORIGINAL\n', {
      'Profile-Title': 'base64:' + Buffer.from('测试配置').toString('base64'),
      'Subscription-Userinfo': 'upload=12;download=34;total=1000;expire=2000000000'
    }), response('PRIVATE_UPDATED'), response('PRIVATE_UPDATED', { 'profile-title': url }));
    const imported = await app.sub.readSubscription('hiddify://import/' + encodeURIComponent(url + '#unused'));
    assert.deepEqual(imported, { source: url, title: '测试配置', content: 'PRIVATE_ORIGINAL', usage, serverHours: 0,
      keepHeader: undefined, hints: undefined, downloadNotice: undefined });
    assert.equal((await app.sub.readSubscription(url + '#A%20B')).title, 'A B');
    assert.equal((await app.sub.readSubscription(url)).title, 'profiles.invalid');
    for (const { source, options } of app.requests) {
      assert.equal(source, url);
      assert.equal(options.method, 'GET');
      assert.match(options.header['User-Agent'], /HiddifyNext/);
      assert.equal(options.usingCache, false);
      assert.equal(options.maxLimit, 8 * 1024 * 1024);
      assert.ok(options.connectTimeout > 0 && options.readTimeout > 0);
      assert.ok(options.maxRedirects <= 4);
    }
  });

  await check('overrides only the subscription User-Agent and refuses header injection', async app => {
    app.expectedRequests = 2;
    app.replies.push(response('PRIVATE_ORIGINAL'), response('PRIVATE_UPDATED'));
    await fails(app.ui.importProfile(url, '', 'Client\r\nX-Header: test'), /User-Agent/);
    const profile = await app.ui.importProfile(url, '', 'Custom/1');
    await app.ui.refresh(profile.id, 'Custom/2');
    assert.deepEqual(app.requests.map(r => r.options.header['User-Agent']), ['Custom/1', 'Custom/2']);
  });

  await check('HWID is opt-in and HTTPS-only, skips redirects and stays out of stored profiles', async app => {
    app.expectedRequests = 4;
    app.replies.push(response('PRIVATE_ORIGINAL'), response('PRIVATE_UPDATED'), response('PRIVATE_UPDATED'),
      response('PRIVATE_UPDATED'));
    const profile = await app.ui.importProfile(url, '', 'Client');
    app.testHwid = 'FAKE_TEST_HWID';
    await app.ui.refresh(profile.id);
    await app.ui.importProfile('http://profiles.invalid/plain', 'plain');
    await app.ui.importProfile('https://new.invalid/list', 'another', '', false,
      { username: 'test', password: 'pass' });
    const options = app.requests.map(r => r.options);
    assert.deepEqual(options.map(r => r.header['x-hwid']), [undefined, app.testHwid, undefined, app.testHwid]);
    assert.deepEqual(options.map(r => r.maxRedirects), [4, 0, 4, 0]);
    assert.match(options[3].header.Authorization, /^Basic /);
    assert.doesNotMatch(JSON.stringify(app.db.prepare('SELECT * FROM profiles').all()), /FAKE_TEST_HWID/);
  });

  await check('independent hop uses its own revision, Keep Top and selected index, and never writes the main choice', async app => {
    const extra = await app.ui.importProfile('PRIVATE_ORIGINAL', 'hop');
    const main = await app.ui.importProfile('PRIVATE_LOCAL','main');
    const config = {chainStatus:'extra_security',chainGroup:true,chainProfileId:extra.id,chainMode:'profile',chainNode:'#hdy-auto#'};
    const active = await app.extension.active();
    const runtime = JSON.parse(await app.extension.nativeSettings(active,config));
    assert.equal(runtime.chainContent,'PRIVATE_ORIGINAL');
    assert.equal(active.chainCount,names.length);
    assert.equal(active.chainRevision,extra.updatedAt);
    assert.equal(runtime.chainGroup,true);
    assert.equal(runtime.chainKeepTop.follow,true);
    assert.equal(runtime.chainNode,'#hdy-auto#');
    assert.equal(config.chainContent,undefined);
    assert.equal(config.chainKeepTop,undefined);
    const pinned = {...config,chainNode:names[1]};
    assert.equal(JSON.parse(await app.extension.nativeSettings(active,pinned)).chainNode,names[1]);
    assert.notEqual(await app.ui.measurementKey(config),await app.ui.measurementKey(pinned));
    assert.equal((await app.ui.active()).id,main.id);
    assert.equal((await app.ui.active()).selected,'Local');
    await fails(app.extension.nativeSettings(active,{...config,chainProfileId:main.id}), /已失效/);
    await fails(app.extension.nativeSettings(active,{...pinned,chainNode:'missing'}), /已失效/);
    await app.ui.remove(extra.id);
    await fails(app.extension.nativeSettings(active,config), /已失效/);
  });

  await check('chain bodies are resolved only at runtime and stale nodes do not fall back', async app => {
    const extra = await app.ui.importProfile('PRIVATE_LOCAL', '');
    const main = await app.ui.importProfile('PRIVATE_ORIGINAL', '');
    const current = await app.extension.active();
    const second = { chainStatus: 'unblocker', chainProfileId: extra.id, chainNode: 'Local' };
    const data = await app.extension.nativeSettings(current, second);
    assert.equal(JSON.parse(data).chainContent, 'PRIVATE_LOCAL');
    assert.equal(JSON.parse(data).mainProfileId, main.id);
    assert.equal(second.chainContent, undefined);
    assert.equal((await app.ui.active()).id, main.id);
    const same = {chainStatus:'extra_security', chainProfileId:main.id, chainNode:names[1]};
    const joined = JSON.parse(await app.extension.nativeSettings(current, same));
    assert.equal(joined.mainProfileId, main.id);
    assert.equal(joined.chainContent, undefined);
    await fails(app.ui.nativeSettings(current, {...same,chainNode:'missing'}), /已失效/);
    await app.ui.remove(extra.id);
    await fails(app.extension.nativeSettings(current, second), /已失效/);
    const off = JSON.parse(await app.extension.nativeSettings(current, {chainStatus:'off', chainContent:'PRIVATE'}));
    assert.equal(off.chainContent, undefined);
  });

  await check('a stale selection cannot survive a concurrent profile refresh', async app => {
    const profile = await app.ui.importProfile('PRIVATE_LOCAL', '');
    app.beforeUpdate = () => app.db.exec('UPDATE profiles SET updated=updated+1');
    await fails(app.ui.select(profile.id, '#hdy-auto#'), /无法保存/);
    assert.equal((await app.ui.active()).selected, 'Local');
  });

  await check('service consent, canonical runtime settings and manual exit selection', async app => {
    const main = await app.ui.importProfile('PRIVATE_ORIGINAL', '');
    await app.ui.select(main.id, names[0]);
    const fixed = await app.extension.active();
    const auto = {...fixed, selected: '#hdy-auto#'};
    const stale = { chainProfileId: 'stale', chainNode: 'PRIVATE_NODE', chainContent: 'PRIVATE_CHAIN' };
    for (const mode of ['warp_auto', 'warp', 'warp_awg', 'warp_masque', 'psiphon']) {
      const provider = mode === 'psiphon' ? 'psiphon' : 'warp';
      const config = {...stale, chainStatus: 'unblocker', chainMode: mode,
        chainConsent: provider, psiphonRegion: 'US' };
      const raw = await app.extension.nativeSettings(auto, config);
      assert.doesNotMatch(raw, /PRIVATE_|stale/);
      const runtime = JSON.parse(raw);
      assert.equal(runtime.chainProfileId, '');
      assert.equal(runtime.chainNode, '');
      assert.equal(runtime.chainMode, mode);
      assert.equal(runtime.psiphonRegion, mode === 'psiphon' ? 'US' : '');
      const providerHops = { unblocker: { 'license-key': 'LICENSE', 'protocol-mode': 'direct',
        'conduit-pairing-id': 'PRIVATE_PAIR', 'endpoint': 'profile' },
        extraSecurity: { 'license-key': 'PRIVATE_OTHER' }, keepServer: true };
      const limited = JSON.parse(await app.extension.nativeSettings(auto, {...config, providerHops}));
      assert.doesNotMatch(JSON.stringify(limited), /PRIVATE_|providerHops/);
      assert.equal(limited.provider.warp?.['license-key'], provider === 'warp' ? 'LICENSE' : undefined);
      assert.equal(limited.provider.psiphon?.['protocol-mode'], provider === 'psiphon' ? 'direct' : undefined);
      assert.notEqual(await app.ui.measurementKey(config), await app.ui.measurementKey({...config, providerHops}));
      const disabled = JSON.parse(await app.extension.nativeSettings(auto, {...config, chainStatus: 'off', providerHops}));
      assert.deepEqual(disabled.provider, { keepServer: true });
      assert.equal(config.chainNode, 'PRIVATE_NODE');
      const exit = {...config, chainStatus: 'extra_security'};
      assert.equal(JSON.parse(await app.extension.nativeSettings(auto, exit)).chainStatus, 'extra_security');
      assert.equal(JSON.parse(await app.extension.nativeSettings(fixed, exit)).chainStatus, 'extra_security');
      for (const wrong of ['', undefined, provider === 'warp' ? 'psiphon' : 'warp']) {
        await fails(app.extension.nativeSettings(fixed, {...config, chainConsent: wrong}), /授权/);
        assert.equal(await app.ui.measurementKey({...config, chainConsent: wrong}), '');
      }
      const off = JSON.parse(await app.extension.nativeSettings(auto, {...config, chainStatus: 'off'}));
      assert.equal(off.chainMode, 'profile');
      assert.equal(off.chainConsent, '');
      assert.equal(off.chainContent, undefined);
    }
    const psiphon = { chainStatus: 'unblocker', chainMode: 'psiphon', chainConsent: 'psiphon', psiphonRegion: 'JP' };
    for (const invalid of ['gb', 'USA', 'U2', 17]) {
      await fails(app.extension.nativeSettings(fixed, {...psiphon, psiphonRegion: invalid}), /地区/);
    }
    await fails(app.extension.nativeSettings(fixed, {...psiphon, chainMode: 'unknown'}), /类型/);
    app.settings = psiphon;
    await app.ui.remember(main, {delays: [100, 25], downloads: [0, 1000], uploads: [100, 0]});
    assert.equal((await app.extension.active()).bestIndex, 1);
    app.settings = {...psiphon, ...stale};
    assert.equal((await app.extension.active()).bestIndex, 1);
    app.settings = {...psiphon, psiphonRegion: 'US'};
    assert.equal((await app.extension.active()).bestIndex, -1);
    const warp = {...psiphon, chainMode: 'warp', chainConsent:'warp'};
    assert.notEqual(await app.ui.measurementKey(warp), await app.ui.measurementKey({...warp, chainMode: 'warp_masque'}));
  });

  await check('measurements and startup choice belong to a route and a chain revision', async app => {
    const extra = await app.ui.importProfile('PRIVATE_LOCAL', '');
    const main = await app.ui.importProfile('PRIVATE_ORIGINAL', '');
    const route = { chainStatus: 'unblocker', chainProfileId: extra.id, chainNode: 'Local',
      tlsFragment: true, tlsFragmentSize: '10-30', testUrl: 'https://PRIVATE.invalid',
      autoMode: 'lowest', transferCheck: false, rules: [] };
    app.settings = route;
    const values = { delays: [100, 25], downloads: [0, 1000], uploads: [100, 0] };
    await app.ui.remember(main, values);
    const first = await app.extension.active();
    assert.equal(first.bestIndex, 1);
    assert.doesNotMatch(app.db.prepare('SELECT data FROM measurements').get().data, /Local|PRIVATE/);
    for (const change of [{ chainNode: 'Different' }, { chainStatus: 'off' }, { chainProfileId: main.id },
      { tlsFragmentSize: '5-12' }, { tlsPadding: true }, { tlsMixedSniCase: true }, { testUrl: 'https://other.invalid' },
      { timeoutMs: 2000 }, { autoMode: 'speed' }, { transferCheck: true, uploadBytes: 1024 },
      { dns: 'google' }, { rules: [{ outbound: 'block' }] }]) {
      app.settings = { ...route, ...change };
      assert.equal((await app.extension.active()).bestIndex, -1);
      assert.deepEqual((await app.ui.measurements(main.id, main.updatedAt)).delays, []);
    }
    const options = await app.extension.nativeSettings(first, { ...route, bestIndex: 1, tlsFragment: false });
    assert.equal(JSON.parse(options).bestIndex, -1);
    app.settings = { ...route, theme: 'dark', haptics: true, notify: true };
    assert.equal((await app.extension.active()).bestIndex, 1);
    app.db.prepare('UPDATE profiles SET updated=updated+1 WHERE id=?').run(extra.id);
    assert.equal((await app.extension.active()).bestIndex, -1);
    app.db.prepare('UPDATE measurements SET data=?').run(JSON.stringify(values));
    assert.equal((await app.extension.active()).bestIndex, -1);
  });

  await check('selection persists across UI and extension, refresh preserves order', async app => {
    app.expectedRequests = 4;
    app.replies.push(response('PRIVATE_ORIGINAL'), response('PRIVATE_UPDATED'),
      response('PRIVATE_UPDATED'), response('PRIVATE_REPLACED'));
    await fails(app.extension.active(), /先添加/);
    const remote = await app.ui.importProfile(url + '#original', '  My profile ');
    assert.equal(remote.name, 'My profile');
    assert.equal(remote.remote, true);
    assert.deepEqual(remote.nodes, names);
    await app.ui.select(remote.id, names[1]);
    await fails(app.ui.select(remote.id, 'Missing'), /失效/);
    const restarted = app.process().profiles;
    assert.deepEqual(await restarted.active(), { id: remote.id, selected: names[1], content: 'PRIVATE_ORIGINAL',
      updatedAt: remote.updatedAt, nodes: names, bestIndex: -1, protectedConfig: false });
    const local = await restarted.importProfile('PRIVATE_LOCAL', '');
    assert.equal(local.remote, false);
    await fails(restarted.refresh(local.id), /本地配置/);
    const refreshed = await app.ui.refresh(remote.id);
    assert.equal(refreshed.selected, names[1]);
    assert.ok(refreshed.updatedAt > remote.updatedAt);
    assert.equal((await app.extension.active()).id, local.id);
    assert.deepEqual(await restarted.list(), [local, refreshed].map(persisted));
    assert.doesNotMatch(JSON.stringify(await restarted.list()), /PRIVATE_|https?:\/\//);
    const duplicate = await restarted.importProfile(url + '#another', '');
    assert.equal(duplicate.id, remote.id);
    assert.equal(duplicate.name, 'My profile');
    assert.equal(duplicate.selected, names[1]);
    assert.equal((await app.ui.list()).length, 2);
    assert.equal((await app.extension.active()).id, remote.id);
    const replacement = await app.ui.refresh(remote.id);
    assert.deepEqual(await app.extension.active(), { id: remote.id, selected: 'South', content: 'PRIVATE_REPLACED',
      updatedAt: replacement.updatedAt, nodes: ['South'], bestIndex: -1, protectedConfig: false });
    await app.ui.remove(remote.id);
    assert.equal((await app.extension.active()).id, local.id);
    await app.ui.remove(local.id);
    assert.deepEqual(await restarted.list(), []);
    await fails(app.extension.active(), /先添加/);
    assert.equal(app.opens.length, 3);
  });

  await check('auto persists while measurements expire and cannot follow a reordered subscription', async app => {
    app.expectedRequests = 2;
    app.replies.push(response('PRIVATE_ORIGINAL'), response('PRIVATE_UPDATED'));
    const original = await app.ui.importProfile(url, '');
    await app.ui.select(original.id, '#hdy-auto#');
    const sample = {delays: [-1, 150], downloads: [0, 100000], uploads: [0, 30000]};
    await app.ui.remember(original, sample);
    assert.equal((await app.extension.active()).bestIndex, 1);
    app.db.exec('UPDATE measurements SET tested=tested-86400000');
    assert.equal((await app.extension.active()).bestIndex, -1);
    const refreshed = await app.ui.refresh(original.id);
    assert.equal(refreshed.selected, '#hdy-auto#');
    assert.equal((await app.extension.active()).bestIndex, -1);
    await app.ui.remember(refreshed, {...sample, delays: [100, 200]});
    await app.ui.remember(original, sample);
    assert.equal((await app.extension.active()).bestIndex, 0);
    await app.ui.remove(original.id);
    assert.equal(app.db.prepare('SELECT count(*) n FROM measurements').get().n, 0);
  });

  await check('failed refresh retains selected node, payload and metadata', async app => {
    const failures = [
      [transportError, /无法下载/], [response('PRIVATE_ERROR', {}, 503), /HTTP 503/],
      [response(' '), /有效内容/], [response('a\0b'), /有效内容/],
      [response('<!DOCTYPE html>PRIVATE_FORM'), /网页/], [response('PRIVATE_EMPTY'), /没有可用节点/],
      [response('PRIVATE_INVALID'), /无法解析/], [response('PRIVATE_JSON'), /读取失败/],
      [response('PRIVATE_THROW'), /读取失败/]
    ];
    app.expectedRequests = 3 + failures.length;
    app.replies.push(response('PRIVATE_ORIGINAL', { 'subscription-userinfo': 'total=200' }));
    const profile = await app.ui.importProfile(url, '');
    await app.ui.select(profile.id, names[1]);
    const before = await app.ui.list();
    const active = await app.extension.active();
    for (const [reply, error] of failures) {
      app.replies.push(reply);
      if (reply === transportError || reply.responseCode === 503) app.replies.push(reply);
      await fails(app.ui.refresh(profile.id), error);
      const [after] = await app.ui.list();
      assert.ok(after.failedSince > 0);
      assert.ok(after.lastAttempt > before[0].lastAttempt);
      assert.match(after.lastFailure, error);
      assert.deepEqual({ ...after, failedSince: 0, lastAttempt: before[0].lastAttempt, lastFailure: '' }, before[0]);
      assert.deepEqual(await app.extension.active(), active);
    }
  });

  await check('deletion during a pending refresh does not restore the profile', async app => {
    app.expectedRequests = 2;
    const pending = Promise.withResolvers();
    const started = Promise.withResolvers();
    app.replies.push(response('PRIVATE_ORIGINAL'), () => {
      started.resolve();
      return pending.promise;
    });
    const profile = await app.ui.importProfile(url, '');
    const refreshing = app.ui.refresh(profile.id);
    await started.promise;
    await app.ui.remove(profile.id);
    pending.resolve(response('PRIVATE_UPDATED'));
    await fails(refreshing, /未保存/);
    assert.deepEqual(await app.ui.list(), []);
    await fails(app.extension.active(), /先添加/);
  });

  await check('reopen after lock and keep prior record after a database error', async app => {
    app.locked = true;
    await fails(app.ui.list(), /解锁/);
    app.locked = false;
    app.expectedRequests = 2;
    app.replies.push(response('PRIVATE_ORIGINAL'), response('PRIVATE_UPDATED'));
    const profile = await app.ui.importProfile(url, '');
    const before = await app.extension.active();
    app.db.exec("CREATE TRIGGER reject_write BEFORE UPDATE ON profiles BEGIN SELECT RAISE(ABORT, 'PRIVATE_IO'); END;");
    await fails(app.ui.refresh(profile.id), /未保存/);
    assert.deepEqual(await app.extension.active(), before);
    app.db.exec('DROP TRIGGER reject_write');
    app.db.exec("UPDATE profiles SET usage = 'invalid'");
    await fails(app.ui.list(), /读取配置列表失败/);
  });

  await check('a concurrent selection wins if made between the refresh read and write', async app => {
    app.expectedRequests = 2;
    app.replies.push(response('PRIVATE_ORIGINAL'), response('PRIVATE_UPDATED'));
    const original = await app.ui.importProfile(url, '');
    app.beforeUpdate = () => app.db.prepare('UPDATE profiles SET selected=? WHERE id=?').run(names[1], original.id);
    await fails(app.ui.refresh(original.id), /未保存/);
    assert.deepEqual(await app.extension.active(), { id: original.id, content: 'PRIVATE_ORIGINAL', selected: names[1],
      updatedAt: original.updatedAt, nodes: names, bestIndex: -1, protectedConfig: false });
  });

  await check('server schedule, inline metadata and provider header precedence', async app => {
    const inline = '# profile-title: Private%20List\n// Profile-Update-Interval: 12\n' +
      '# subscription-userinfo: upload=3; download=4; total=100; expire=7\nPRIVATE_ORIGINAL';
    app.expectedRequests = 5;
    app.replies.push(response(inline, { 'profile-update-interval': '4', 'Profile-Title': 'Panel' }),
      response(Buffer.from(inline).toString('base64')), response('PRIVATE_ORIGINAL', {
        'Content-Disposition': "attachment; filename*=UTF-8''%E6%B5%8B%E8%AF%95.txt",
        'profile-update-interval': '30000'
      }), response('PRIVATE_ORIGINAL', {'Profile-Update-Interval': '0.5'}), response('PRIVATE_ORIGINAL'));
    const fromHttp = await app.sub.readSubscription(url);
    assert.equal(fromHttp.serverHours, 4);
    assert.equal(fromHttp.title, 'Panel');
    assert.equal(fromHttp.usage.expire, 0);
    assert.equal(fromHttp.usage.upload, 3);
    const decoded = await app.sub.readSubscription(url);
    assert.equal(decoded.title, 'Private List');
    assert.equal(decoded.serverHours, 12);
    const bounded = await app.sub.readSubscription(url);
    assert.equal(bounded.serverHours, 8760);
    assert.equal(bounded.title, '测试.txt');
    assert.equal((await app.sub.readSubscription(url)).serverHours, 0);
    const missing = await app.ui.importProfile(url, '');
    assert.equal(schedule.intervalFor(missing), 0);
    assert.equal(schedule.isDue(missing, missing.updatedAt + 90 * 86400000), false);
    assert.equal((await app.sub.readSubscription(inline)).title, 'Private List');
  });

  await check('retry exactly once on transient errors but never retry 404 or invalid certificates', async app => {
    const badCert = () => { throw {code: 2300060, message: 'PRIVATE_CERT'}; };
    app.expectedRequests = 8;
    app.replies.push(transportError, response('PRIVATE_ORIGINAL'), response('', {}, 429), response('PRIVATE_UPDATED'),
      response('', {}, 503), response('PRIVATE_REPLACED'), response('', {}, 404), badCert);
    const p = await app.ui.importProfile(url, '');
    await app.ui.select(p.id, names[0]);
    assert.equal((await app.ui.refresh(p.id)).selected, 'North');
    assert.equal((await app.ui.refresh(p.id)).selected, 'South');
    await fails(app.ui.refresh(p.id), /HTTP 404/);
    await fails(app.ui.refresh(p.id), /证书/);
    assert.deepEqual(app.pauses, [1000, 1000, 1000]);
  });

  await check('automatic update cadence, failure cool-down and manual recovery', async app => {
    const hour = 3600000;
    app.expectedRequests = 3;
    const header = { 'Profile-Update-Interval': '6' };
    app.replies.push(response('PRIVATE_ORIGINAL', header), response('', {}, 410), response('PRIVATE_ORIGINAL', header));
    const p = await app.ui.importProfile(url, '');
    const due = p.updatedAt + 6 * hour;
    assert.equal(schedule.intervalFor(p), 6);
    assert.equal(schedule.isDue(p, due - 1), false);
    assert.equal(schedule.isDue(p, due), true);
    assert.equal(schedule.isDue({ ...p, remote: false }, due), false);
    assert.equal(schedule.isDue({ ...p, intervalHours: -1 }, due), false);
    assert.equal(schedule.isDue({ ...p, intervalHours: 3 }, due - 3 * hour), true);
    await fails(app.ui.refresh(p.id), /410/);
    const [failed] = await app.process().profiles.list();
    assert.equal(failed.failedSince, due);
    assert.equal(schedule.isDue({ ...failed, lastAttempt: due }, due + 899999), false);
    assert.equal(schedule.isDue({ ...failed, lastAttempt: due }, due + 900000), true);
    assert.equal(schedule.isDue(failed, due + 72 * hour - 1), true);
    assert.equal(schedule.isDue(failed, due + 72 * hour), false);
    assert.equal(schedule.isStale(failed, due + 72 * hour), true);
    const done = await app.ui.refresh(p.id);
    assert.equal(done.failedSince, 0);
    assert.equal(done.lastFailure, '');
    assert.equal(done.contentChanged, false);
    assert.equal(schedule.isDue(done, done.updatedAt + 100 * hour), true);
  });

  await check('legacy rows are manual until opted in; pin and rename never switch profiles', async app => {
    app.expectedRequests = 1;
    app.replies.push(response('PRIVATE_ORIGINAL'));
    const p = await app.ui.importProfile(url, 'Old');
    await app.ui.select(p.id, names[1]);
    app.db.prepare('UPDATE profiles SET usage=?').run(JSON.stringify(usage));
    const [legacy] = await app.extension.list();
    assert.equal(legacy.intervalHours, -1);
    assert.equal(schedule.isDue(legacy, legacy.updatedAt + 400 * 86400000), false);
    const second = await app.ui.importProfile('PRIVATE_LOCAL', '');
    await app.ui.pin(p.id, true);
    const detail = await app.ui.detail(p.id);
    assert.deepEqual(detail, { source: url, content: 'PRIVATE_ORIGINAL' });
    await app.ui.edit(p.id, 'New title', detail.content, 8, p.updatedAt);
    const [active, changed] = await app.process().profiles.list();
    assert.equal(active.id, second.id);
    assert.equal(changed.name, 'New title');
    assert.equal(changed.selected, names[1]);
    assert.equal(changed.total, usage.total);
    assert.equal(changed.pinned, true);
    assert.equal(changed.updatedAt, legacy.updatedAt);
    assert.equal(schedule.intervalFor(changed), 8);
    assert.equal((await app.extension.active()).id, second.id);
    assert.equal(await app.ui.findSource(' PRIVATE_LOCAL\n'), second.id);
    await app.ui.pin(p.id, false);
    assert.equal((await app.ui.list())[1].pinned, false);
  });

  await check('content edits preserve choices, refuse stale editors and validate before writing', async app => {
    app.expectedRequests = 1;
    app.replies.push(response('PRIVATE_ORIGINAL'));
    const p = await app.ui.importProfile(url, 'First');
    await app.ui.select(p.id, names[1]);
    await fails(app.ui.edit(p.id, '   ', 'PRIVATE_UPDATED', 9, p.updatedAt), /名称/);
    await fails(app.ui.edit(p.id, 'Changed', 'PRIVATE_INVALID', 9, p.updatedAt), /无法解析/);
    await fails(app.ui.edit(p.id, 'Changed', 'PRIVATE_UPDATED', 0.5, p.updatedAt), /间隔/);
    await fails(app.ui.edit(p.id, 'Changed', 'PRIVATE_UPDATED', 8761, p.updatedAt), /间隔/);
    await fails(app.ui.edit(p.id, 'Changed', url, 9, p.updatedAt), /填写配置/);
    assert.equal((await app.ui.list())[0].name, 'First');
    await app.ui.edit(p.id, 'Changed', 'PRIVATE_UPDATED', 9, p.updatedAt);
    const [changed] = await app.extension.list();
    assert.ok(changed.updatedAt > p.updatedAt);
    assert.equal(changed.selected, names[1]);
    await fails(app.ui.edit(p.id, 'Stale', 'PRIVATE_ORIGINAL', 14, p.updatedAt), /重新打开/);
    assert.deepEqual(await app.ui.detail(p.id), { source: url, content: 'PRIVATE_UPDATED' });
    await app.ui.edit(p.id, 'Changed', 'PRIVATE_REPLACED', -1, changed.updatedAt);
    assert.equal((await app.extension.active()).selected, 'South');
  });

  await check('same-source copies can update independently and keep their own history', async app => {
    app.expectedRequests = 5;
    app.replies.push(response('PRIVATE_ORIGINAL'), response('PRIVATE_REPLACED'), response('PRIVATE_UPDATED'),
      response('', {}, 404), response('PRIVATE_LOCAL'));
    const one = await app.ui.importProfile(url, 'A');
    const two = await app.ui.importProfile(url + '#copied', 'B', '', true);
    assert.notEqual(one.id, two.id);
    assert.equal(await app.ui.findSource('hiddify://import/' + encodeURIComponent(url + '#name')), one.id);
    const refreshed = await app.ui.refresh(one.id);
    assert.equal(refreshed.contentChanged, true);
    assert.equal((await app.extension.active()).id, two.id);
    await fails(app.ui.refresh(one.id), /HTTP 404/);
    assert.equal((await app.ui.refresh(two.id)).name, 'B');
    const [active, previous] = await app.process().profiles.list();
    assert.equal(active.lastFailure, '');
    assert.match(previous.lastFailure, /HTTP 404/);
    assert.equal((await app.ui.detail(one.id)).content, 'PRIVATE_UPDATED');
    assert.equal((await app.ui.detail(two.id)).content, 'PRIVATE_LOCAL');
  });

  await check('typed challenges survive refresh without replacing the selected profile or leaking remote data', async app => {
    const { Login, Password, WrongPassword } = report.ProfileAccess;
    const challenges = [
      [response('',{'www-authenticate':'Basic realm="PRIVATE_REALM"'},401),Login],
      [response('',{'WWW-Authenticate':'Digest realm="PRIVATE_REALM", bAsIc realm="PRIVATE_OTHER"'},401),Login],
      [response('',{'www-authenticate':'Bearer realm="PRIVATE_REALM, Basic access"'},401),undefined],
      [response('',{'www-authenticate':'Digest realm=basic'},401),undefined],
      [() => { throw {code:2300094}; },Login],
      [response('PRIVATE_LOCKED'),Password],
      [response('henc://PRIVATE_UNSUPPORTED'),Password],
      [response('henc://PRIVATE_UNSUPPORTED'),WrongPassword],
      [response('',{'www-authenticate':'Bearer realm="PRIVATE_REALM"'},401),undefined]
    ];
    app.expectedRequests = challenges.length + 1;
    app.replies.push(response('PRIVATE_ORIGINAL'));
    const active = await app.ui.importProfile(url,'Test');
    await app.ui.select(active.id,names[1]);
    for (const [reply,kind] of challenges) {
      app.replies.push(reply);
      const secret = kind === WrongPassword ? 'PRIVATE_WRONG' : undefined;
      await assert.rejects(app.ui.refresh(active.id,'',undefined,secret),error => {
        assert.equal(error instanceof report.ProfileAccessError,kind !== undefined);
        assert.equal(error.kind,kind);
        assert.doesNotMatch(error.message,/PRIVATE_|https?:\/\//);
        return true;
      });
      const [saved] = await app.ui.list();
      assert.deepEqual([saved.id,saved.updatedAt,saved.selected],[active.id,active.updatedAt,names[1]]);
      assert.doesNotMatch(saved.lastFailure,/PRIVATE_|https?:\/\//);
      assert.equal((await app.ui.detail(saved.id)).content,'PRIVATE_ORIGINAL');
    }
  });

  await check('Basic challenge, encrypted persistence, no redirect, replacement and credential removal', async app => {
    const login = { username: 'PRIVATE_USER', password: 'PRIVATE_PASSWORD' };
    const login2 = { username: 'PRIVATE_USER', password: 'PRIVATE_REVISED' };
    const basic = auth => 'Basic ' + Buffer.from(auth.username + ':' + auth.password).toString('base64');
    app.expectedRequests = 5;
    app.replies.push(response('', { 'www-authenticate': 'Basic realm="PRIVATE_SECRET"' }, 401),
      response('PRIVATE_ORIGINAL'), response('PRIVATE_UPDATED'), response('PRIVATE_ORIGINAL'), response('PRIVATE_UPDATED'));
    assert.match(app.authError(login, url.replace('https:', 'http:')), /HTTPS/);
    assert.match(app.authError({ username: 'bad:name', password: 'pass' }, url), /用户名/);
    await fails(app.ui.importProfile(url.replace('https:', 'http:'), 'x', '', false, login), /HTTPS/);
    await fails(app.ui.importProfile(url, 'x'), /订阅需要用户名和密码/);
    const created = await app.ui.importProfile(url, 'x', '', false, login);
    const refreshed = await app.process().profiles.refresh(created.id);
    assert.equal(refreshed.hasAuth, true);
    const active = await app.extension.active();
    const detail = await app.ui.detail(created.id);
    assert.equal(detail.source, url);
    for (const output of [active, detail, await app.ui.list()]) {
      const serialized = JSON.stringify(output);
      assert.ok(!serialized.includes(basic(login)));
      assert.doesNotMatch(serialized, /PRIVATE_(USER|PASSWORD)/);
    }
    await app.ui.edit(created.id, 'x', detail.content, 12, refreshed.updatedAt, login2);
    const updated = await app.ui.refresh(created.id);
    await app.ui.edit(created.id, 'x', 'PRIVATE_ORIGINAL', 12, updated.updatedAt, { username: '', password: '' });
    assert.equal((await app.ui.refresh(created.id)).hasAuth, false);
    const network = app.requests.map(r => r.options);
    assert.deepEqual(network.map(opt => opt.maxRedirects), [4, 0, 0, 0, 4]);
    assert.deepEqual(network.map(opt => opt.header.Authorization),
      [undefined, basic(login), basic(login), basic(login2), undefined]);
    assert.ok(app.requests.every(r => r.source === url));
  });

  await check('duplicate without network retains the original and creates an independent manual copy', async app => {
    app.expectedRequests = 3;
    app.replies.push(response('PRIVATE_ORIGINAL', { 'Profile-Update-Interval': '8' }),
      response('', {}, 404), response('PRIVATE_UPDATED'));
    const original = await app.ui.importProfile(url, 'Example', '', false, {
      username: 'PRIVATE_USER', password: 'PRIVATE_PASSWORD'
    });
    await app.ui.select(original.id, names[1]);
    await app.ui.pin(original.id, true);
    await fails(app.ui.refresh(original.id), /404/);
    const [source] = await app.ui.list();
    await app.ui.duplicate(original.id);
    await app.ui.duplicate(original.id);
    assert.equal(app.requests.length, 2, 'duplicating must not fetch another copy');
    const [active, copy2, copy] = await app.process().profiles.list();
    assert.deepEqual(active, source);
    assert.equal((await app.extension.active()).id, original.id);
    assert.equal(await app.ui.findSource(url), original.id);
    assert.equal(new Set([active.id, copy.id, copy2.id]).size, 3);
    assert.equal(copy.name, 'Example · 副本');
    assert.equal(copy2.name, 'Example · 副本 2');
    for (const p of [copy, copy2]) {
      assert.equal(p.selected, names[1]);
      assert.equal(p.pinned, false);
      assert.equal(p.lastFailure, '');
      assert.equal(p.failedSince, 0);
      assert.equal(p.hasAuth, true);
      assert.equal(p.intervalHours, -1);
      assert.equal(schedule.isDue(p, p.updatedAt + 30 * 86400000), false);
      assert.deepEqual(await app.ui.detail(p.id), { source: url, content: 'PRIVATE_ORIGINAL' });
    }
    await app.ui.refresh(copy.id);
    assert.equal(app.requests[2].options.header.Authorization, app.requests[0].options.header.Authorization);
    assert.deepEqual((await app.ui.list())[0], source);
    assert.equal((await app.ui.detail(copy.id)).content, 'PRIVATE_UPDATED');
    assert.equal((await app.ui.detail(copy2.id)).content, 'PRIVATE_ORIGINAL');
  });

  await check('local duplicate is editable independently, and rejected writes leave no partial copy', async app => {
    const local = await app.ui.importProfile('PRIVATE_LOCAL', 'Local');
    const second = await app.ui.importProfile('PRIVATE_ORIGINAL', 'Second');
    await app.ui.duplicate(local.id);
    const [active, original, copy] = await app.ui.list();
    assert.equal(active.id, second.id);
    assert.equal(original.id, local.id);
    assert.equal(copy.remote, false);
    await app.ui.edit(copy.id, copy.name, 'PRIVATE_REPLACED', -1, copy.updatedAt);
    assert.equal((await app.extension.detail(original.id)).content, 'PRIVATE_LOCAL');
    assert.equal((await app.extension.detail(copy.id)).content, 'PRIVATE_REPLACED');
    app.db.exec("CREATE TRIGGER fail_dup BEFORE INSERT ON profiles BEGIN SELECT RAISE(ABORT, 'PRIVATE_IO'); END;");
    await fails(app.ui.duplicate(original.id), /副本/);
    await fails(app.ui.duplicate('missing'), /已删除/);
    assert.equal((await app.ui.list()).length, 3);
  });

  await check('only authenticated original ciphertext is shareable from a protected row', async app => {
    for (const text of ['henc://PRIVATE_SEALED', '{"_enc":"PRIVATE_FIELDS"}']) {
      const p = await app.ui.importProfile(text, 'Locked');
      assert.equal(p.protectedConfig, true);
      assert.equal((await app.ui.sealedDetail(p.id, p.updatedAt)).text, text);
      await fails(app.ui.sealedDetail(p.id, p.updatedAt + 1), /变更/);
      await fails(app.ui.duplicate(p.id), /受保护/);
      assert.deepEqual(await app.ui.detail(p.id), { source: '', content: '' });
      await fails(app.ui.edit(p.id, 'Locked', 'PRIVATE_LOCAL', 0, p.updatedAt), /受保护/);
      await app.ui.edit(p.id, 'Renamed', '', -1, p.updatedAt);
      assert.equal((await app.extension.active()).content, text);
      assert.equal((await app.ui.list())[0].name, 'Renamed');
    }
  });

  await check('encrypted subscriptions never use ArkTS HTTP, expose their URL or share the downloaded body', async app => {
    const source = 'henc://PRIVATE_LINK';
    app.fallback = {status:200,problem:0,body:'PRIVATE_ORIGINAL',header:{}};
    const p = await app.ui.importProfile(source, '');
    assert.equal(p.protectedConfig, true);
    assert.equal(p.remote, true);
    assert.equal(app.lastBackup.source, source);
    assert.equal(app.requests.length,0);
    assert.equal((await app.ui.sealedDetail(p.id,p.updatedAt)).text, source);
    assert.deepEqual(await app.ui.detail(p.id), {source:'',content:''});
    assert.equal(await app.ui.findSource(source),p.id);
    app.fallback.body = 'PRIVATE_UPDATED';
    const refreshed = await app.ui.refresh(p.id);
    assert.equal((await app.ui.sealedDetail(p.id,refreshed.updatedAt)).text,source);
    app.fallback.body = 'henc://FOREIGN';
    await fails(app.ui.refresh(p.id), /本机公钥/);
    assert.equal((await app.extension.active()).content,'PRIVATE_UPDATED');
    await app.ui.importProfile('ENCODED_FIXTURE','');
    assert.equal((await app.extension.active()).content,'PRIVATE_LOCAL');
  });

  await check('password unlock only after a successful parse; authentication never enters storage', async app => {
    const p = await app.ui.importProfile('henc://PRIVATE_SEALED', 'Locked');
    await fails(app.ui.unlock(p.id, 'wrong', p.updatedAt), /解锁失败/);
    await fails(app.ui.unlock(p.id, 'TEST_PASSWORD', p.updatedAt + 1), /变更/);
    assert.equal((await app.ui.detail(p.id)).content, '');
    await app.ui.unlock(p.id, 'TEST_PASSWORD', p.updatedAt);
    assert.equal((await app.ui.detail(p.id)).content, 'PRIVATE_LOCAL');
    await fails(app.ui.importProfile('henc://PRIVATE_UNSUPPORTED', 'Test'), /解锁密码/);
    await fails(app.ui.importProfile('henc://PRIVATE_UNSUPPORTED', 'Test', '', false, undefined, 'wrong'), /解锁失败/);
    await app.ui.importProfile('henc://PRIVATE_UNSUPPORTED', 'Test', '', false, undefined, 'TEST_PASSWORD');
    assert.doesNotMatch(JSON.stringify(app.db.prepare('select * from profiles').all()), /TEST_PASSWORD/);
    const cfg = settings.defaultSettings();
    const baseline = await app.ui.measurementKey(cfg);
    assert.notEqual(await app.ui.measurementKey({...cfg, dnsStrategy:'prefer_ipv4'}), baseline);
    assert.notEqual(await app.ui.measurementKey({...cfg, directDnsStrategy:'ipv6_only'}), baseline);
    assert.notEqual(await app.ui.measurementKey({...cfg, fakeDns:true}), baseline);
    assert.equal(await app.ui.measurementKey({...cfg, ruleUpdateHours:24}), baseline);
    app.cnRevision = 'new-generation';
    assert.notEqual(await app.ui.measurementKey(cfg), baseline);
    const opts = JSON.parse(await app.ui.nativeSettings(await app.ui.active(), cfg));
    assert.equal(opts.cnRevision, 'new-generation');
    app.cnRevision = '';
    cfg.ruleSets = [{file:'custom-test.json', name:'PRIVATE_LABEL', url:'https://test.invalid/PRIVATE_URL',
      outbound:'block', enabled:true}];
    assert.notEqual(await app.ui.measurementKey(cfg), baseline);
    const prepared = await app.ui.nativeSettings(await app.ui.active(), cfg);
    assert.doesNotMatch(prepared, /PRIVATE_URL|PRIVATE_LABEL/);
    assert.match(prepared, /custom-test/);
  });

  await check('an edit made during refresh wins even if the stale response fails', async app => {
    app.expectedRequests = 2;
    const pending = Promise.withResolvers();
    const started = Promise.withResolvers();
    app.replies.push(response('PRIVATE_ORIGINAL'), () => { started.resolve(); return pending.promise; });
    const p = await app.ui.importProfile(url, 'x');
    const refreshing = app.ui.refresh(p.id);
    await started.promise;
    await app.ui.edit(p.id, 'New', 'PRIVATE_UPDATED', 12, p.updatedAt);
    pending.resolve(response('PRIVATE_INVALID'));
    await fails(refreshing, /未保存/);
    const [changed] = await app.ui.list();
    assert.equal(changed.lastFailure, '');
    assert.equal(changed.name, 'New');
    assert.equal((await app.ui.detail(p.id)).content, 'PRIVATE_UPDATED');
  });

  await check('a stale download cannot overwrite a new profile with the same URL', async app => {
    app.expectedRequests = 3;
    const pending = Promise.withResolvers();
    const started = Promise.withResolvers();
    app.replies.push(response('PRIVATE_ORIGINAL'), () => {
      started.resolve();
      return pending.promise;
    }, response('PRIVATE_REPLACED'));
    const original = await app.ui.importProfile(url, '');
    const refreshing = app.ui.refresh(original.id);
    await started.promise;
    await app.ui.remove(original.id);
    const replacement = await app.ui.importProfile(url, 'New');
    assert.notEqual(replacement.id, original.id);
    pending.resolve(response('PRIVATE_UPDATED'));
    await fails(refreshing, /未保存/);
    assert.deepEqual(await app.ui.list(), [persisted(replacement)]);
    assert.equal((await app.extension.active()).content, 'PRIVATE_REPLACED');
  });
}

main().catch(err => { console.error(err); process.exitCode = 1; });
