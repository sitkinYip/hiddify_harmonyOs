// Run Use-DevEco.ps1 first, then node tools/Test-Diagnostics.cjs.
// Simulates the native core, kit APIs and private event channel. No real user,
// subscription, traffic, storage, timer or device is accessed.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const base = path.resolve(__dirname, '../entry/src/main/ets/vpn');
const sources = new Map();
const sentry = 'PRIVATE_SAMPLE';
const tick = () => new Promise(resolve => setImmediate(resolve));
const id = () => crypto.randomUUID();
const bundle = 'com.test.app';
const session = id();

function flow(overrides = {}) {
  return {
    id: id(), network: 'tcp', source: '172.19.0.1:40319', destination: '192.0.2.123:443',
    original: '', host: 'example.invalid', inbound: 'vpn', inboundType: 'tun', protocol: 'tls',
    chain: ['proxy', 'auto', 'node:0'], startedAt: 1234000, upload: 122, download: 622,
    uploadSpeed: 45, downloadSpeed: 22, process: sentry, rule: '', url: sentry, ...overrides
  };
}

function snapshot(items, n = items.length) {
  return { code: 0, token: sentry, connections: { items, total: n, matched: items.length,
    uploadTotal: 1200, downloadTotal: 1900, secret: sentry } };
}

function info(index = 1) {
  const addr = { ip: '192.0.2.3', country: 'XX', region: '', city: '', asn: '', org: '', token: sentry,
    kinds: ['mobile'], risk: 0 };
  return { code: 0, secret: sentry, meta: { index, protocol: 'socks', port: 3128, server: addr, exit: addr,
    authorization: sentry, services: [{ id: 'chatgpt', category: 1, status: 1, detail: 'HTTP 200', url: sentry }] } };
}

function fixture(chain = {}) {
  const modules = new Map();
  const timers = new Map();
  const received = [], dispatched = [], requests = [], calls = [], names = [];
  let serial = 0;
  const f = {
    received, dispatched, requests, calls, names, timers,
    uid: async () => 502, name: async uid => 'com.example.test' + uid,
    respond: () => snapshot([]),
    exec: async (req, hidden = false) => {
      const result = await f.server.execute(typeof req === 'string' ? req : JSON.stringify(req), 3, hidden);
      assert.ok(!result.includes(sentry), 'unexpected field reached the UI');
      return JSON.parse(result);
    },
    page: async options => (await f.exec({ op: 'connections', owners: true, ...options })).connections
  };
  const hooks = {
    '@kit.AbilityKit': { bundleManager: {
      async getBundleNameByUid(uid) { names.push(uid); return f.name(uid); },
      getBundleNameByUidSync(uid) {
        if (uid === 503) throw Error(sentry);
        return sentry;
      }
    } },
    '@kit.ArkTS': { process: { uid: 501 }, util: { generateRandomUUID: id } },
    '@kit.ArkData': {},
    '@kit.CoreFileKit': {},
    '@kit.NetworkKit': { connection: {
      ProtocolType: { PROTO_TYPE_TCP: 6, PROTO_TYPE_UDP: 17 },
      getConnectOwnerUidSync(protocol, local, remote) {
        calls.push([protocol,local,remote]);
        if (protocol === 17 && local.family === 2) throw Error(sentry);
        if (protocol === 17) return -1;
        return local.family === 2 ? 503 : 501;
      },
      async getConnectOwnerUid(protocol, local, remote) {
        calls.push([protocol, local, remote]);
        return f.uid(protocol, local, remote);
      }
    } },
    'libhiddify.so': { default: { async command(raw) {
      assert.ok(!raw.includes(sentry), 'request body, raw profile or caller-controlled key escaped');
      const req = JSON.parse(raw);
      requests.push(req);
      return JSON.stringify(await f.respond(req));
    } } },
    '../profiles/ProfileStore': { AUTO_NODE: '#hdy-auto#' },
    './VpnChannel': {
      COMMAND: 'command', STATUS: 'status', Signal: { NodeRequest: 1, NodeResult: 2 },
      notify(name, event, sid, signal, data) {
        assert.equal(name, bundle);
        assert.equal(sid, session);
        assert.ok(!data.includes(sentry), 'unauthorized field in event');
        assert.equal(event, signal === 1 ? 'command' : 'status');
        (signal === 1 ? dispatched : received).push(JSON.parse(data));
      }
    }
  };
  function load(name) {
    if (name === './ProviderOptions') name = '../settings/ProviderOptions';
    if (hooks[name]) return hooks[name];
    if (modules.has(name)) return modules.get(name);
    if (!sources.has(name)) {
      const ark = fs.readFileSync(path.resolve(base, name + '.ets'), 'utf8');
      sources.set(name, ts.transpileModule(ark, {
        compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
      }).outputText);
    }
    const exp = {};
    new Function('exports', 'require', 'setTimeout', 'clearTimeout', sources.get(name))(exp, load,
      (fn, delay) => { timers.set(++serial, { fn, delay }); return serial; }, timer => timers.delete(timer));
    modules.set(name, exp);
    return exp;
  }
  f.server = new (load('./Diagnostics').Diagnostics)();
  const { NodeClient, SessionNodes } = load('./NodeCommands');
  f.client = new NodeClient();
  f.nodes = new SessionNodes({}, {
    protectedConfig: true, id: sentry, content: sentry, nodes: [sentry, sentry, sentry], ...chain
  }, () => assert.fail('failure callback should never run for diagnostics'));
  f.send = req => f.client.request(bundle, session, 'diagnostic', -1, JSON.stringify(req)).then(JSON.parse);
  f.route = request => f.nodes.execute(bundle, session, JSON.stringify(request));
  f.deliver = part => f.client.receive(JSON.stringify(part));
  return f;
}

async function cardSamples() {
  const f = fixture({chainCount:2, chainRevision:123});
  const table = Array(4096).fill(43);
  f.respond = req => ({code:0, selected:-1, active:2, delay:44, recent:1, distributed:req.op === 'chainCardStatus',
    delays:table, downloads:table, uploads:table, usage:table, secret:sentry});
  const roundTrip = async (op, detail = '') => {
    const response = f.client.request(bundle, session, op, -1, detail);
    const offset = f.received.length;
    await f.route(f.dispatched.at(-1));
    const parts = f.received.slice(offset);
    if (op !== 'status') {
      assert.equal(parts.length,1);
      assert.ok(parts[0].data.length < 192);
    }
    for (const part of parts) f.deliver(part);
    return JSON.parse(await response);
  };
  const main = {code:0, selected:-1, active:2, distributed:false, recent:-1, delay:44};
  assert.deepEqual(await roundTrip('cardStatus'),main);
  assert.equal((await roundTrip('chainCardStatus','122')).code,26);
  assert.equal(f.requests.length,1,'stale chain revision reached native code');
  assert.deepEqual(await roundTrip('chainCardStatus','123'),{...main, active:-1, distributed:true, recent:1});
  assert.deepEqual(JSON.parse(await f.nodes.local('cardStatus',-1,'')),main);
  assert.equal(JSON.parse(await f.client.request(bundle,session,'cardStatus',0)).code,20);
  const page = await roundTrip('status');
  assert.deepEqual(page.usage,table);
  assert.deepEqual(page.delays,table);
  assert.equal(f.timers.size,0);
  console.log('PASS compact card IPC, chain revision, local proxy and full 4096-member foreground status');
}

async function addresses() {
  const f = fixture();
  const rows = [
    flow(), flow({ network: 'udp', source: '[fdfe:dcba:9876::1]:65535', destination: 'example.invalid:443',
      original: '[fc00::9]:1' }),
    flow({ source: '172.19.0.1:40101', destination: 'example.invalid:80', original: '198.18.0.9:80' }),
    flow({ source: '[::ffff:192.0.2.1]:443', destination: '[2001:db8::2]:443' }),
    ...['host.invalid:80','192.0.2.1:0','1.1.1.1:65536','1000.2.3.4:80','127.1:80','[::::]:22',
      '[::1]:65536','::1:22','[::1]:443','[1.2.3.4]:443','127.0.0.1:80/path'].map(destination => flow({destination})),
    flow({ network: 'icmp' }), flow({ source: '' }), flow({ destination: 1 })
  ];
  f.respond = () => snapshot(rows);
  const hidden = await f.page({ owners:false });
  assert.equal(f.calls.length, 0);
  assert.ok(hidden.items.every(row => row.process === ''));
  const loaded = await f.page();
  assert.equal(f.calls.length, 4);
  assert.deepEqual(f.calls[0], [6,{address:'172.19.0.1',family:1,port:40319},{address:'192.0.2.123',family:1,port:443}]);
  assert.deepEqual(f.calls[1], [17,{address:'fdfe:dcba:9876::1',family:2,port:65535},{address:'fc00::9',family:2,port:1}]);
  assert.deepEqual(f.calls[2][2], {address:'198.18.0.9',family:1,port:80});
  assert.equal(f.calls[3][1].address, '::ffff:192.0.2.1');
  assert.ok(loaded.items.slice(4).every(row => !row.process));
  await f.page();
  assert.equal(f.calls.length, 4);
  const replacement = flow();
  f.respond = () => snapshot([replacement]);
  await f.page();
  assert.equal(f.calls.length, 5, 'a reused port acquired a stale application');
  console.log('PASS IPv4, IPv6, UDP, original synthetic addresses, invalid endpoints, UID opt-out and port reuse');
}

async function identities() {
  const f = fixture();
  const rows = Array.from({length: 11}, (_, i) => flow({source: '172.19.0.1:' + (i+1)}));
  f.respond = () => snapshot(rows);
  f.uid = async (_protocol,local) => {
    if (local.port === 1) throw Error(sentry);
    return [0,0,-1,1.5,NaN,2147483648,501,502,503,504,505,506][local.port];
  };
  f.name = async uid => {
    if (uid === 502) throw Error(sentry);
    if (uid === 503) return '';
    if (uid === 504) return 'https://bad.invalid/' + sentry;
    if (uid === 506) return undefined;
    return 'com.example.app';
  };
  assert.deepEqual((await f.page()).items.map(row => row.process),
    ['', '', '', '', '', 'Hiddify', 'UID 502', 'UID 503', 'UID 504', 'com.example.app', 'UID 506']);
  assert.deepEqual(f.names, [502,503,504,505,506]);
  const next = flow();
  f.respond = () => snapshot([next], 61);
  f.uid = async () => 505;
  await f.page({offset: 60});
  assert.equal(f.requests.at(-1).offset, 60);
  await f.page({ query:'EXAMPLE.APP' });
  assert.deepEqual(f.requests.at(-1).matches, {[rows[9].id]:true,[next.id]:true});
  await f.page({ query:'UID 502' });
  assert.deepEqual(f.requests.at(-1).matches, {[rows[6].id]:true});
  await f.page({ owners:false });
  await f.page({ query:'example' });
  assert.deepEqual(f.requests.at(-1).matches, {});
  console.log('PASS self, missing UID, package lookup, UID fallback, cached cross-page matches and privacy reset');
}

async function concurrent() {
  const f = fixture();
  const items = Array.from({length: 60}, () => flow());
  f.respond = () => snapshot(items);
  let peak = 0, current = 0;
  f.uid = async () => {
    peak = Math.max(peak, ++current);
    await tick();
    current--;
    return 502;
  };
  assert.equal((await f.page()).items.length,60);
  assert.equal(peak,8);
  await f.page({ owners:false });
  let release;
  const gate = new Promise(resolve => { release = resolve; });
  f.uid = async () => { await gate; return 502; };
  const loading = f.page();
  await tick();
  const off = await f.page({ owners:false });
  assert.ok(off.items.every(row => !row.process));
  release();
  assert.ok((await loading).items.every(row => !row.process));
  f.respond = () => snapshot([]);
  await f.page({query:'example'});
  assert.deepEqual(f.requests.at(-1).matches,{});
  assert.equal(f.calls.length,68);
  console.log('PASS per-page concurrency cap, owner lookup disabled while awaiting a result, no late cache writes');
}

async function ownerProbe() {
  const f = fixture();
  const v6 = { source:'[fdfe:dcba:9876::1]:2345', destination:'[2001:db8::1]:80' };
  const rows = [...Array.from({ length: 10 }, () => flow()), flow({ network:'udp' }),
    flow(v6), flow({ ...v6, network:'udp' }), flow({ inboundType:'mixed', network:'udp' }),
    flow({ source:'127.0.0.1:8787', network:'udp' }),flow({ ...v6, original:'malformed' })];
  f.respond = () => snapshot(rows);
  for (const extra of [{source:'127.0.0.1:1'},{uid:1},{network:'tcp'},{query:'needle'},{items:rows}]) {
    assert.equal((await f.exec({op:'ownerProbe',...extra})).code,20);
  }
  assert.equal(f.calls.length,0);
  assert.equal(f.requests.length,0);
  assert.deepEqual(await f.exec({op:'ownerProbe'}),{code:0,samples:[
    {checked:3,named:3,uidOnly:0,denied:0},
    {checked:1,named:0,uidOnly:0,denied:0},
    {checked:1,named:0,uidOnly:1,denied:0},
    {checked:1,named:0,uidOnly:0,denied:1}
  ]});
  assert.equal(f.calls.length,6);
  assert.equal((await f.exec({op:'ownerProbe'})).code,23);
  assert.deepEqual(f.requests,[{op:'connections',offset:0,limit:60}]);
  console.log('PASS owner check limits TUN flow sampling, excludes supplied tuples and returns aggregate counts only');
}

async function boundaries() {
  const f = fixture();
  for (const q of ['','{','null','x'.repeat(2049),{op:'reload'},{op:'status'},{op:'closeConnection',id:'ALL'},
    {op:'closeConnection',id:'bad'},{op:'metadata',index:-2},{op:'metadata',index:3},{op:'services',index:1.5},
    {op:'services',sites:['url']},{op:'services',sites:['../bad']},{op:'services',sites:Array(22).fill('ip_type')},
    {op:'connections',offset:-1},{op:'connections',offset:1.5},{op:'connections',offset:1000001},
    {op:'connections',query:3},{op:'connections',query:'a'.repeat(257)}]) {
    assert.equal((await f.exec(q)).code,20);
  }
  assert.equal(f.requests.length,0);
  const attack = { content:sentry, settings:sentry, path:sentry, matches:{[sentry]:true}, hidden:false };
  const uuid = id();
  for (const conn of ['all',uuid.toUpperCase()]) {
    f.respond = () => info();
    assert.deepEqual(await f.exec({op:'closeConnection',id:conn,...attack}),{code:0});
    assert.deepEqual(f.requests.at(-1),{op:'closeConnection',id:conn.toLowerCase()});
  }
  f.respond = () => snapshot([]);
  await f.exec({op:'connections',limit:500,owners:'true',...attack});
  assert.deepEqual(f.requests.at(-1),{op:'connections',offset:0,limit:60,query:'',owners:false});
  f.respond = () => snapshot(Array.from({length:61},()=>flow()));
  assert.equal((await f.exec({op:'connections'})).code,20);
  for (const bad of [null, flow({id:'invalid'}), flow({id:[uuid]})]) {
    f.respond = () => snapshot([bad]);
    assert.equal((await f.exec({op:'connections'})).code,20);
  }
  f.respond = () => info();
  const secondary = {op:'metadata', index:4, secondary:true, revision:'45', hidden:false};
  for (const [count,revision] of [[5,'44'],[4,'45'],[0,'45']]) {
    const invalid = await f.server.execute(JSON.stringify(secondary), 1, true, count, revision);
    assert.equal(JSON.parse(invalid).code,20);
  }
  const reply = await f.server.execute(JSON.stringify(secondary), 1, true, 5, '45');
  assert.equal(JSON.parse(reply).meta.server.ip, '');
  assert.deepEqual(f.requests.at(-1), {op:'metadata', index:4, secondary:true, hidden:true, sites:[]});
  for (const op of ['metadata','services','locate','hopTest','inspectStatus']) {
    const data = await f.exec({op,index:1,sites:['chatgpt'],...attack},true);
    assert.deepEqual(f.requests.at(-1), {op,index:1,sites:['chatgpt'],hidden:true});
    assert.equal(data.meta.port,0);
    assert.equal(data.meta.server.ip,'');
    assert.equal(data.meta.server.kinds,undefined);
    assert.equal(data.meta.server.risk,undefined);
    assert.equal(data.meta.exit.ip,'192.0.2.3');
    assert.deepEqual(data.meta.exit.kinds,['mobile']);
    assert.equal(data.meta.exit.risk,0);
    assert.equal(data.meta.services[0].detail,'HTTP 200');
  }
  assert.equal((await f.exec({op:'metadata',index:1,hidden:true})).meta.port,3128);
  assert.equal(f.requests.at(-1).hidden,false);
  assert.deepEqual(await f.exec({op:'inspectCancel'}),{code:0});
  f.respond = () => ({code:23,error:sentry,meta:info().meta});
  assert.deepEqual(await f.exec({op:'metadata'}),{code:23});
  console.log('PASS bounded command and response fields, malformed requests, nested redaction, authoritative protection flag');
}

async function fragments() {
  const f = fixture();
  const items = Array.from({length:60},(_,i) => flow({rule:'测试🌐'.repeat(58),upload:i}));
  f.respond = req => req.op==='connections' ? snapshot(items) : info();
  const p1 = f.send({op:'connections'});
  const p2 = f.send({op:'metadata',index:1});
  await Promise.all(f.dispatched.map(f.route));
  assert.equal(f.dispatched.length,2);
  assert.ok(f.received.length>=6);
  assert.ok(f.received.every(part => part.data.length<=3200 && part.count<=64));
  const first = f.received[0];
  for (const modified of [{id:id()},{offset:-1},{offset:0.5},{count:65},{data:'?'.repeat(3201)}]) {
    f.deliver({...first,...modified});
  }
  f.client.receive('{');
  f.deliver(first);
  f.deliver({...first,count:1,data:'wrong'});
  f.deliver(first);
  for (const part of f.received.reverse()) f.deliver(part);
  const data = await p1;
  assert.equal(data.connections.items.length,60);
  assert.deepEqual(data.connections.items.map(item => item.rule),items.map(item => item.rule));
  assert.equal((await p2).meta.port,0);
  assert.equal(f.timers.size,0);
  f.respond = () => snapshot([flow({rule:'x'.repeat(3200*64)})]);
  const huge = f.send({op:'connections'});
  await f.route(f.dispatched.at(-1));
  f.deliver(f.received.at(-1));
  assert.equal((await huge).code,18);
  f.respond = () => { throw Error(sentry); };
  const error = f.send({op:'metadata'});
  await f.route(f.dispatched.at(-1));
  f.deliver(f.received.at(-1));
  assert.equal((await error).code,20);
  const pending = Array.from({length:12}, () => f.send({op:'metadata'}));
  assert.equal((await f.send({op:'metadata'})).code,23);
  const [timer] = f.timers.values();
  assert.equal(timer.delay,6000);
  timer.fn();
  assert.equal((await pending[0]).code,24);
  f.client.close();
  assert.ok((await Promise.all(pending.slice(1))).every(item => item.code===22));
  assert.equal(f.timers.size,0);
  f.nodes.close();
  const calls = f.requests.length;
  await f.route(f.dispatched[0]);
  assert.equal(f.requests.length,calls);
  assert.equal((await f.send({op:'connections',query:'x'.repeat(2049)})).code,20);
  console.log('PASS diagnostic fragmentation, reversed and replayed packets, timeouts, duplicate requests and shutdown');
}

(async () => {
  await cardSamples();
  await addresses();
  await identities();
  await concurrent();
  await ownerProbe();
  await boundaries();
  await fragments();
})().catch(err => { console.error(err); process.exitCode = 1; });
