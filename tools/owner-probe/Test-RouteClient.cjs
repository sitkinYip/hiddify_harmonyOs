// In-memory socket doubles. No device, physical network, relay or real sockets.
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const source = fs.readFileSync(path.join(__dirname, 'device', 'RouteClient.ets'), 'utf8');
const code = ts.transpileModule(source, { compilerOptions: { target: ts.ScriptTarget.ES2021,
  module: ts.ModuleKind.CommonJS } }).outputText;
const CLIENTS = ['test.alpha','test.beta'];
const local = ['172.19.0.1','fdfe:dcba:9876::1'];
const remote = ['192.0.2.174','2001:db8:1234:5678:9abc:def0:aaaa:2222'];
const headers = ['00000001c00002aeb018','0000000420010db8123456789abcdef0aaaa2222b018'];
const log = [];
const handle = {netId:3, async bindSocket(client) {client.pinned = true;}};
const props = {
  interfaceName:'vpn-tun',
  linkAddresses:local.map((address,i)=>({address:{address},prefixLength:[30,64][i]})),
  routes:['0.0.0.0','::'].map(address=>({destination:{address:{address},prefixLength:0},
    isDefaultRoute:true,hasGateway:false}))
};
let state;
function frame(bytes, address, port) {
  return {message:Uint8Array.from(bytes).buffer, remoteInfo:{address,port}};
}
function client(tcp) {
  const callbacks = {};
  const out = {
    on(name,fn){callbacks[name]=fn;},
    emit(name,message){callbacks[name](message);},
    async bind(addr){
      this.local = {...addr};
      if (addr.port===39419) {
        assert.deepEqual(addr,{address:'127.0.0.1',family:1,port:39419});
        assert.equal(tcp,false);
        assert.equal(state.server,undefined);
        state.server=this;
      } else {
        assert.equal(addr.address,local[addr.family-1]);
        this.local.port=44333;
      }
    },
    async getLocalAddress(){return this.local;},
    async connect({address}){this.dest=address;},
    async close(){assert.ok(state.open.delete(this));},
    async send({address,data}){
      if (this===state.server) {
        assert.equal(address.address,'127.0.0.1');
        assert.equal(address.family,1);
        const index = address.port-32100;
        assert.ok(index===0||index===1);
        assert.equal(Buffer.from(data).toString('hex'), headers[index]+'41434b');
        state.replies++;
        const source = state.mode==='wrong-peer' ? '192.0.2.1' : remote[index];
        state.clients[index].emit('message',frame(Buffer.from('ACK'),source,45080));
        return;
      }
      assert.equal(this.pinned,true);
      assert.equal(data,'Hdy'+state.label);
      const index=this.local.family-1;
      assert.deepEqual(address??this.dest,{address:remote[index],family:index+1,port:45080});
      if (tcp) {
        this.emit('message',frame(Buffer.from('A')));
        this.emit('message',frame(Buffer.from('CK')));
        this.emit('close');
        return;
      }
      state.clients[index]=this;
      if (state.mode==='spoof') {
        this.emit('message',frame(Buffer.from('ACK'),remote[index],45080));
        return;
      }
      const packet=Buffer.concat([Buffer.from(headers[index],'hex'),Buffer.from(data)]);
      const inject=(buf,ip='127.0.0.1',port=32100+index)=>state.server.emit('message',frame(buf,ip,port));
      inject(packet,'127.0.0.2');
      inject(packet,'198.51.100.1');
      inject(packet,'127.0.0.1',39419);
      inject(packet,'127.0.0.1',0);
      inject(packet.subarray(0,-1));
      inject(Buffer.concat([packet,Buffer.alloc(1)]));
      for (let pos=0;pos<packet.length;pos++) {
        const altered = Buffer.from(packet);
        altered[pos] ^= 1;
        inject(altered);
      }
      if (state.mode==='bad-only') return;
      if (state.mode==='cancel') state.active=false;
      inject(packet);
      inject(packet);
    }
  };
  state.open.add(out);
  return out;
}
const kits = {
  './DeviceFixture':{CLIENTS,ProbeFailure:class ProbeFailure extends Error{}},
  '@kit.ArkTS':{process:{uid:123}},
  '@kit.PerformanceAnalysisKit':{hilog:{info:(_d,_t,_f,text)=>log.push(text),warn:()=>{}}},
  '@kit.NetworkKit':{
    socket:{constructTCPSocketInstance:()=>client(true),constructUDPSocketInstance:()=>client(false)},
    connection:{
      getAllNetsSync:()=>[handle],getConnectionPropertiesSync:()=>props,
      getNetCapabilitiesSync:()=>({bearerTypes:[4]}),NetBearType:{BEARER_VPN:4}
    }
  }
};
const src = {};
new Function('exports','require','setTimeout','clearTimeout',code)(src,key=>kits[key],
  (fn,ms)=>{assert.ok(ms<2000);return setTimeout(fn,15);},clearTimeout);

async function run(mode,index=0) {
  state={active:true,label:index?'B':'A',mode,clients:[],open:new Set(),replies:0};
  const outcome = await src.send(CLIENTS[index],123,()=>state.active);
  assert.equal(state.open.size,0);
  assert.equal(state.replies,['ok','wrong-peer'].includes(mode)?2:0);
  return outcome;
}
(async()=>{
  assert.equal(45080,0xb018);
  for (const index of [0,1]) {
    assert.match(await run('ok',index),/TCP4 ack .*TCP6 ack\nUDP4 ack .*UDP6 ack/);
  }
  assert.match(await run('bad-only'),/UDP4 timeout .*UDP6 timeout/);
  assert.match(await run('wrong-peer'),/UDP4 invalid .*UDP6 invalid/);
  assert.match(await run('spoof'),/UDP4 invalid .*UDP6 invalid/);
  assert.match(await run('cancel'),/UDP4 cancelled/);
  props.routes.pop();
  assert.match(await run('blocked'),/vpn-routes/);
  assert.doesNotMatch(log.join('|'),/127\.|192\.0|2001:|test\.alpha|32100|45080|39419/);
  console.log('PASS TCP/UDP v4/v6, exact loopback SOCKS5 frames, rejected spoofing and teardown');
})().catch(err=>{console.error(err);process.exitCode=1;});
