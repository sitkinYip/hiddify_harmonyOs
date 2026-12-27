// Simulator-independent host tests. No sockets, device or OS network access.
const assert = require('node:assert/strict');
const path = require('node:path');
const fs = require('node:fs');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const timers = [], log = [], mocks = {};
function load(name) {
  if (mocks[name]) return mocks[name];
  const file = path.join(__dirname, name === './OwnerFixture' ? 'vpn' : 'device', name + '.ets');
  const src = fs.readFileSync(file, 'utf8');
  const code = ts.transpileModule(src, { compilerOptions: { target: ts.ScriptTarget.ES2021,
    module: ts.ModuleKind.CommonJS } }).outputText;
  const out = mocks[name] = {};
  new Function('exports', 'require', 'setTimeout', 'clearTimeout', code)(out, load,
    (fn, ms) => ms === 400 ? setImmediate(fn) : timers.push({fn, ms}),
    id => { if (id > 0) timers[id-1].cancelled = true; });
  return out;
}

let reads = [], clicks, opens = 0, closes = 0, sends = 0, sockets = 0, bound = 0;
const clients = [11000, 11001];
const processMock = { uid: 11002 };
const wifi = { netId: 200 }, vpn = { netId: 201 };
let nets = [wifi];
const connection = {
  NetBearType: {BEARER_VPN:4}, ProtocolType: {PROTO_TYPE_TCP:6,PROTO_TYPE_UDP:17},
  getAllNetsSync: () => nets,
  getNetCapabilitiesSync: h => ({ bearerTypes: h === wifi ? [1] : [4] }),
  getConnectionPropertiesSync: h => { assert.equal(h, vpn); return props; }
};
const net = mocks['@kit.NetworkKit'] = { connection, VpnExtensionAbility:class {} };
mocks['@kit.ArkTS'] = {process: processMock};
const expectedOwners = mocks['./ExpectedOwners'] = {EXPECTED:clients};
mocks['@kit.CoreFileKit'] = {fileIo:{
  readTextSync: () => String(clicks), unlinkSync: () => { clicks = undefined; },
  readSync: (_, buffer) => {
    const data = reads.shift();
    if (!data) throw {code:13900010};
    new Uint8Array(buffer).set(data);
    return data.length;
  }
}};
const bundleManager = {};
mocks['@kit.AbilityKit'] = {bundleManager};
function record(_d, _tag, _fmt, msg) { log.push(msg); }
mocks['@kit.PerformanceAnalysisKit'] = {hilog:{info:record, warn:record}};
const {CLIENTS, OBSERVER, TRIALS, firstPacket, noVpn, observerConfig, verifiedVpn, DEADLINE} = load('./DeviceFixture');
const {send} = load('./Client');
const Observer = load('./ProbeVpn').default;
const config = observerConfig();
assert.deepEqual(CLIENTS, ['com.sitkinyip.hdyownera', 'com.sitkinyip.hdyownerb']);
assert.deepEqual(config.trustedApplications, CLIENTS);
assert.deepEqual(config.dnsAddresses, []);
assert.equal(config.isBlocking, false);
assert.equal(config.blockedApplications, undefined);
assert.deepEqual(config.routes.map(r=>[r.destination.address.address,r.destination.prefixLength,r.isDefaultRoute,r.hasGateway]),
  [['192.0.2.174',32,false,false],['2001:db8:1234:5678:9abc:def0:aaaa:2222',128,false,false]]);
let props = {routes:config.routes, linkAddresses:config.addresses, interfaceName:'vpn-tun', dnses:[]};
const validProps = props;
function socket() {
  sockets++;
  return {
    async bind(target) { this.local = target; },
    async close() { sockets--; },
    async getLocalAddress() { return this.local; },
    async connect({address}) { this.submit(address); throw new Error('expected timeout'); },
    async send({address,data}) { assert.equal(data, 'H'); this.submit(address); },
    submit(address) {
      assert.equal(this.pinned, true);
      assert.equal(this.local.port, 44001 + sends);
      assert.equal(address.port, 45001 + sends);
      sends++;
    }
  };
}
net.socket = { constructTCPSocketInstance:socket, constructUDPSocketInstance:socket };
net.vpnExtension = {
  stopVpnExtensionAbility:async()=>{},
  createVpnConnection: () => ({
    async create(opts) { assert.deepEqual(opts, config); opens++; return 9; },
    async destroy() { closes++; }
  })
};
function packet(i) {
  const v6 = i%4 >= 2, tcp = i%2===0, p = v6 ? 40 : 20;
  const b = Buffer.alloc(p + (tcp ? 20 : 9));
  b[0] = v6 ? 0x60 : 0x45;
  b.writeUInt16BE(b.length - (v6 ? 40 : 0), v6 ? 4 : 2);
  b[v6?6:9] = tcp ? 6 : 17;
  if (v6) {
    for (const [at,last] of [[8,0x1111],[24,0x2222]]) {
      [0x2001,0xdb8,0x1234,0x5678,0x9abc,0xdef0,0xaaaa,last].forEach((n,j)=>b.writeUInt16BE(n,at+2*j));
    }
  } else {
    b.set([192,0,2,173,192,0,2,174],12);
  }
  b.writeUInt16BE(44001+i,p);
  b.writeUInt16BE(45001+i,p+2);
  if (tcp) { b[p+12]=0x50; b[p+13]=2; }
  else { b.writeUInt16BE(9,p+4); b[p+8]=0x48; }
  return b;
}
assert.equal(TRIALS.length, 8);
for (const [i,t] of TRIALS.entries()) {
  const b = packet(i), p = i%4>=2 ? 40 : 20;
  assert.equal(firstPacket(b), t);
  assert.deepEqual(b,packet(i));
  for (let n=0;n<b.length;n++) assert.equal(firstPacket(b.subarray(0,n)),undefined);
  for (const pos of [p-1,p,p+3,p===40?6:9,t.tcp?p+13:p+8]) {
    const altered = Buffer.from(b);
    altered[pos] ^= 1;
    assert.equal(firstPacket(altered), undefined);
  }
}

function start(time) {
  const observer = new Observer();
  observer.context = {applicationInfo:{name:OBSERVER}, cacheDir:'fake'};
  clicks = time;
  observer.onCreate();
  return observer;
}
const flush = () => new Promise(resolve=>setImmediate(resolve));
async function test() {
  const active = () => true;
  processMock.uid = clients[0];
  const run = () => send(CLIENTS[0],clients[0],active);
  assert.equal(noVpn(),true);
  await run();
  nets = [wifi, vpn, {netId:202}];
  await run();
  nets = [wifi, vpn];
  assert.equal(noVpn(),false);
  assert.equal(verifiedVpn(),vpn);
  const routes = config.routes;
  for (const bad of [{interfaceName:'other'}, {linkAddresses:[]}, {linkAddresses:undefined}, {dnses:[{}]}, {routes:[]},
    {routes:undefined}, {routes:[undefined, routes[1]]}, {dnses:null},
    {routes:[routes[0],{...routes[1],isDefaultRoute:true}]},
    {routes:[{...routes[0],isExcludedRoute:true},routes[1]]},
    {routes:[...routes,routes[0]]}]) {
    props = {...validProps,...bad};
    assert.throws(verifiedVpn);
    await run();
  }
  props = {...validProps,dnses:undefined};
  assert.equal(verifiedVpn(),vpn);
  const getProps = connection.getConnectionPropertiesSync;
  connection.getConnectionPropertiesSync = () => {throw {code:2100001, message:'private values'};};
  assert.match(await run(),/vpn-properties-2100001/);
  connection.getConnectionPropertiesSync = getProps;
  vpn.bindSocket = async () => { bound++; nets=[wifi]; };
  await send(CLIENTS[1],clients[1],active);
  await send(OBSERVER,clients[0],active);
  await send(CLIENTS[0],clients[0],()=>false);
  assert.equal(bound,0);
  assert.match(await run(),/no-vpn/);
  assert.equal(bound,1);
  assert.equal(sends,0);
  nets = [wifi,vpn];
  vpn.bindSocket = async () => { throw {code:2100001, message:'private values'}; };
  assert.match(await run(),/bind-vpn-2100001/);
  assert.equal(sends,0);
  vpn.bindSocket = async client => { client.getLocalAddress = async () => undefined; };
  assert.match(await run(),/local-mismatch/);
  assert.equal(sends,0);
  vpn.bindSocket = async client => { client.pinned = true; };
  for (let i=0;i<2;i++) {
    processMock.uid = clients[i];
    assert.match(await send(CLIENTS[i],clients[i],active),/已尝试/);
  }
  assert.equal(sends,8);
  assert.equal(sockets,0);
  processMock.uid = 11002;
  start(Date.now());
  nets = [wifi];
  start(undefined); start(Date.now()-DEADLINE-1000);
  for (const bad of [[], [1], [1,1], [0,2], [1,-1], [1,2.5], [1,2147483648], [processMock.uid,1]]) {
    expectedOwners.EXPECTED = bad;
    start(Date.now());
  }
  assert.equal(opens,0);
  expectedOwners.EXPECTED = clients;
  const observer = start(Date.now());
  await flush();
  assert.equal(opens,1);
  assert.equal(clicks,undefined);
  let count = 0;
  connection.getConnectOwnerUidSync = (proto, local, dest) => {
    const i = count++;
    assert.equal(proto,i%2===0 ? 6 : 17);
    assert.equal(local.port,44001+i);
    assert.equal(dest.port,45001+i);
    if (i===1) return -1;
    if (i===2) throw {code:2100301};
    if (i===3) return clients[1];
    return clients[i<4 ? 0 : 1];
  };
  bundleManager.getBundleNameByUidSync = uid => {
    if (count===5) throw {code:201};
    return CLIENTS[clients.indexOf(uid)];
  };
  reads = [packet(0),packet(0),Buffer.alloc(26),...TRIALS.slice(1).map((_,i)=>packet(i+1))];
  for (let i=0; i<timers.length && i<35; i++) {
    if (!timers[i].cancelled && timers[i].ms<DEADLINE) timers[i].fn();
  }
  await flush();
  observer.onDestroy();
  assert.equal(count,8);
  assert.equal(closes,1);
  const history = log.join('|');
  assert.match(history,/A v4 TCP uid=ok bundle=ok.*uid=unknown.*uid=error.*uid=wrong bundle=wrong.*B v4 TCP uid=ok bundle=error.*B v6 UDP uid=ok bundle=ok.*released samples=8/);
  assert.doesNotMatch(history,/1100[012]|com\.sitkin|4400\d|4500\d|192\.0\.2|2001:db8|private values/);
  start(Date.now());
  await flush();
  timers.find(t=>!t.cancelled && t.ms===DEADLINE).fn();
  await flush();
  assert.equal(closes,2);
  assert.equal(opens,2);
  console.log('PASS distinct client UIDs, eight exact first packets, isolated VPN, binding, redaction and watchdog');
}
test().catch(err=>{console.error(err);process.exitCode=1;});
