// DevEco TypeScript only. The fixtures have no host sockets, TUN or OS network calls.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const modules = {};
const timers = [];
const log = [];
function load(filename) {
  if (modules[filename]) return modules[filename];
  const text = fs.readFileSync(path.join(__dirname, 'vpn', filename + '.ets'), 'utf8');
  const js = ts.transpileModule(text, { compilerOptions: { target: ts.ScriptTarget.ES2021,
    module: ts.ModuleKind.CommonJS } }).outputText;
  const exports = modules[filename] = {};
  new Function('exports','require','setTimeout','clearTimeout',js)(exports,load,
    (callback,ms) => timers.push({callback,ms}), id => { if (id > 0) timers[id-1].cancelled = true; });
  return exports;
}

let handles = [], defaultId = 0, bearer = [4], props;
const connection = {
  NetBearType: { BEARER_VPN:4 }, ProtocolType: {PROTO_TYPE_TCP:6,PROTO_TYPE_UDP:17},
  getAllNetsSync: () => handles,
  getDefaultNetSync: () => ({netId:defaultId}),
  getNetCapabilitiesSync: () => ({bearerTypes:bearer}),
  getConnectionPropertiesSync: () => props
};
const net = modules['@kit.NetworkKit'] = { connection, VpnExtensionAbility:class {} };
const { SAMPLES, classify, isolated, fixtureConfig, fixtureNet, BUNDLE } = load('./OwnerFixture');
const cfg = fixtureConfig();
assert.deepEqual(cfg.trustedApplications,[BUNDLE]);
assert.deepEqual(cfg.dnsAddresses,[]);
assert.equal(cfg.isBlocking,false);
assert.deepEqual(cfg.routes.map(r=>[r.destination.prefixLength,r.isDefaultRoute,r.hasGateway]),
  [[32,false,false],[128,false,false]]);
assert.deepEqual(cfg.routes.map(r=>r.destination.address.address),
  ['192.0.2.174','2001:db8:1234:5678:9abc:def0:aaaa:2222']);
const tun = { netId:132, async bindSocket(client) {client.pinned = true;} };
props = { linkAddresses:cfg.addresses, routes:cfg.routes };
assert.equal(isolated(),true);
assert.equal(fixtureNet(),undefined);
handles = [tun];
assert.equal(isolated(),false);
assert.equal(fixtureNet(),tun);
const { sendSamples } = load('./ProbeClient');
let created = 0, submitted = 0;
net.socket = {constructTCPSocketInstance:fakeSocket,constructUDPSocketInstance:fakeSocket};
function fakeSocket() {
  created++;
  return {async bind(local){this.local=local;}, async getLocalAddress(){return this.local;},
    async close(){}, async connect(){assert.equal(this.pinned,true); submitted++;}, async send(){submitted++;}};
}

function packet(i) {
  const v6 = i>=2, tcp = i%2===0;
  const offset = v6?40:20;
  const frame = Buffer.alloc(offset+(tcp?20:9));
  frame[0] = v6 ? 0x60 : 0x45;
  frame.writeUInt16BE(frame.length-(v6?40:0),v6?4:2);
  frame[v6?6:9] = tcp?6:17;
  if (v6) {
    for (const [pos,host] of [[8,0x1111],[24,0x2222]]) {
      [0x2001,0xdb8,0x1234,0x5678,0x9abc,0xdef0,0xaaaa,host].forEach((word,index)=>
        frame.writeUInt16BE(word,pos+2*index));
    }
  } else {
    frame.set([192,0,2,173,192,0,2,174],12);
  }
  frame.writeUInt16BE(44001+i,offset);
  frame.writeUInt16BE(45001+i,offset+2);
  if (tcp) {frame[offset+12]=0x50;frame[offset+13]=2;}
  else {frame.writeUInt16BE(9,offset+4);frame[offset+8]=0x48;}
  return frame;
}
for (const [i,sample] of SAMPLES.entries()) {
  const raw = packet(i), at = i>=2 ? 40 : 20;
  assert.equal(classify(raw),sample);
  for (let n=0;n<raw.length;n++) assert.equal(classify(raw.subarray(0,n)),undefined);
  for (const pos of [at-1,at,at+3,i>=2?6:9,sample.tcp?at+13:at+8]) {
    const changed = Buffer.from(raw);
    changed[pos] ^= 1;
    assert.equal(classify(changed),undefined);
  }
  if (i<2) {
    raw[6]=0x20;
    assert.equal(classify(raw),undefined);
  }
}

async function test() {
  const allow = () => true;
  await sendSamples(()=>false);
  defaultId=133; await sendSamples(allow); defaultId=0;
  handles=[tun,{netId:133}]; await sendSamples(allow); handles=[tun];
  bearer=[4,1]; await sendSamples(allow); bearer=[4];
  props.routes=[cfg.routes[0]]; await sendSamples(allow);
  props.routes=[...cfg.routes,{...cfg.routes[0],isDefaultRoute:true}]; await sendSamples(allow);
  props.routes=cfg.routes;
  props.linkAddresses=[]; await sendSamples(allow); props.linkAddresses=cfg.addresses;
  assert.equal(created,0);
  let live=true;
  tun.bindSocket=async()=>{live=false;};
  await sendSamples(()=>live);
  assert.equal(created,1);
  assert.equal(submitted,0);
  tun.bindSocket=async()=>{handles=[];};
  await sendSamples(allow);
  assert.equal(submitted,0);
  handles=[tun];
  tun.bindSocket=async client=>{client.pinned=true;};
  assert.match(await sendSamples(allow),/意外接通/);
  assert.equal(submitted,1);
  handles=[];
  const raw = [packet(0),packet(0),Buffer.alloc(10),packet(1),packet(2),packet(3)];
  const looked = [];
  connection.getConnectOwnerUidSync = (protocol,local,remote)=>{
    looked.push([protocol,local.port,remote.port]);
    if (looked.length===2) throw {code:2100301};
    return looked.length===3 ? -1 : looked.length===4 ? 9988 : 1234;
  };
  modules['@kit.AbilityKit']={bundleManager:{getBundleNameByUidSync:()=>BUNDLE}};
  modules['@kit.ArkTS']={process:{uid:1234}};
  modules['@kit.PerformanceAnalysisKit']={hilog:{info:(_a,_b,_c,msg)=>log.push(msg)}};
  modules['@kit.CoreFileKit']={fileIo:{readSync:(_fd,buf)=>{
    const data=raw.shift();
    if (!data) throw {code:13900010};
    new Uint8Array(buf).set(data); return data.length;
  }}};
  let started=0,stopped=0;
  net.vpnExtension={stopVpnExtensionAbility:async()=>{},
    createVpnConnection:()=>({create:async input=>{assert.deepEqual(input,cfg);started++;return 13;},
      destroy:async()=>{stopped++;}})};
  const Probe=load('./ProbeVpn').default;
  const launch=(parameters)=>{
    const app=new Probe();
    app.context={applicationInfo:{name:BUNDLE}};
    app.onCreate({parameters});
    return app;
  };
  launch({}); launch({clicked:Date.now()-62000});
  handles=[tun];launch({clicked:Date.now()});handles=[];
  assert.equal(started,0);
  const app=launch({clicked:Date.now()});
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(started,1);
  for (let i=0;i<timers.length && i<12;i++) {
    if (timers[i].ms < 45000 && !timers[i].cancelled) timers[i].callback();
  }
  await new Promise(resolve=>setImmediate(resolve));
  assert.deepEqual(looked,SAMPLES.map(x=>[x.tcp?6:17,x.local.port,x.remote.port]));
  app.onDestroy();
  assert.equal(stopped,1);
  assert.match(log.join('|'),/self.*lookup-2100301.*unknown.*wrong-owner.*released samples=4/);
  assert.doesNotMatch(log.join('|'),/192\.0\.2|2001:db8|4400\d|4500\d|1234|9988|com\.example/);
  console.log('PASS isolated host routes, gated samples, exact TCP/UDP v4/v6, first packet only, sanitized results, teardown');
}
test().catch(error=>{console.error(error);process.exitCode=1;});
