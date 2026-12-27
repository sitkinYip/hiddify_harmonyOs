// PowerShell: run Use-DevEco.ps1 first. No device, real files, clipboard or network.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
function load(name, kits = {}) {
  const file = path.join(__dirname, '../entry/src/main/ets/profiles', name + '.ets');
  const js = ts.transpileModule(fs.readFileSync(file, 'utf8'), {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
  }).outputText;
  const target = {};
  new Function('exports', 'require', 'canIUse', 'setTimeout', js)(target, id => kits[id], () => true, kits.timer);
  return target;
}
const kits = {
  '@kit.ArkTS': { util: {
    TextDecoder: { create: () => ({ decodeToString: bytes => Buffer.from(bytes).toString() }) },
    TextEncoder: { create: () => ({ encodeInto: text => Buffer.from(text) }) },
    Base64Helper: class {
      decodeSync(text) { return Buffer.from(text, 'base64'); }
      encodeToStringSync(bytes) { return Buffer.from(bytes).toString('base64'); }
    }
  } },
  './ProtocolSchema': load('ProtocolSchema')
};
kits['./ProtocolLink'] = load('ProtocolLink', kits);
const { ProtocolDraft } = load('ProtocolDraft', kits);
const { ProfileDocument, detailInterval, formatProfileJson } = load('ProfileDocument', kits);
assert.equal(detailInterval(-1, 0), '已关闭');
assert.equal(detailInterval(0, 0), '自动 · 服务端未指定周期');
assert.equal(detailInterval(0, 36), '自动 · 1 天 12 小时');
assert.equal(detailInterval(24, 0), '1 天');
assert.equal(detailInterval(7, 0), '7 小时');
assert.throws(() => formatProfileJson('{"bad":'), /JSON/);
console.log('PASS profile interval states and malformed JSON');

const a = { type: 'socks', tag: 'A', server: 'one.invalid', server_port: 1080,
  tls: { enabled: true }, extra: ['must stay'] };
const b = { ...a, tag: 'B' };
const doc = { outbounds: [a, b, a], route: { final: 'B' }, other: { untouched: true } };
const original = JSON.stringify(doc);
const edit = new ProfileDocument(original);
assert.equal(edit.json, true);
assert.equal(edit.filter('SOCKS').length, 3);
assert.equal(edit.filter('b').length, 1);
assert.deepEqual(edit.duplicateIndices, [2]);
assert.deepEqual(JSON.parse(edit.remove(edit.duplicateIndices)), { ...doc, outbounds: [a, b] });
const row = edit.rows[0];
function editBasic(document, row, name, host, port) {
  const draft = new ProtocolDraft(document.format, row.protocol, row.text);
  draft.set(document.format === 'clash' ? 'name' : 'tag', name);
  draft.set('server', host);
  draft.set(document.format === 'clash' ? 'port' : 'server_port', port);
  return draft.render();
}
assert.throws(() => editBasic(edit, row, 'A', 'one.invalid', '65536'), /端口/);
assert.throws(() => editBasic(edit, row, 'A', 'one.invalid', '0'), /端口/);
const replacement = editBasic(edit, row, 'C', 'new.invalid', '443');
const expected = { ...a, tag: 'C', server: 'new.invalid', server_port: 443 };
assert.deepEqual(JSON.parse(edit.replace(row.index, replacement)),
  { ...doc, outbounds: [expected, b, a] });
assert.deepEqual(JSON.parse(edit.replace(-1, replacement)),
  { ...doc, outbounds: [...doc.outbounds, expected] });
assert.throws(() => edit.replace(3, '{}'), /改变/);
assert.throws(() => edit.replace(0, '{}'), /type/);
assert.throws(() => edit.remove([0, 1, 2]), /保留/);
assert.deepEqual(JSON.parse(formatProfileJson(original)), doc);
const clash = { type: 'socks5', name: 'first', server: 'one.invalid', port: 1080, udp: true };
const clashDoc = new ProfileDocument(JSON.stringify({ proxies: [clash] }));
const updated = editBasic(clashDoc, clashDoc.rows[0], 'second', 'two.invalid', '4321');
assert.deepEqual(JSON.parse(updated), { ...clash, name: 'second', server: 'two.invalid', port: 4321 });
const array = new ProfileDocument(JSON.stringify([a, b]));
assert.deepEqual(JSON.parse(array.remove([0])), [b]);
const grouped = new ProfileDocument(JSON.stringify({
  outbounds: [a, b, { type: 'selector', tag: 'r', outbounds: ['A', 'B'], default: 'A' }],
  endpoints: [{ tag: 'wire', peers: [{ detour: 'A' }] }]
}));
const renamed = JSON.parse(grouped.replace(0, replacement));
assert.deepEqual(renamed.outbounds[2], { type: 'selector', tag: 'r', outbounds: ['C', 'B'], default: 'C' });
assert.equal(renamed.endpoints[0].peers[0].detour, 'C');
const deleted = JSON.parse(grouped.remove([0]));
assert.deepEqual(deleted.outbounds[1], { type: 'selector', tag: 'r', outbounds: ['B'] });
assert.equal(deleted.endpoints[0].peers[0].detour, undefined);
const cGroup = new ProfileDocument(JSON.stringify({
  proxies: [clash], 'proxy-groups': [{ name: 'r', proxies: ['first', 'other'] }]
}));
assert.deepEqual(JSON.parse(cGroup.replace(0, updated))['proxy-groups'][0].proxies, ['second', 'other']);
console.log('PASS JSON node edits, strict deduplication, preserved metadata, Clash and array roots');

const uri = 'socks://example.invalid:1080#%E8%8A%82%E7%82%B9';
const other = 'socks://example.invalid:2080';
const lines = new ProfileDocument([uri, '# comment', other, uri].join('\r\n'));
assert.equal(lines.rows[0].name, '节点');
assert.deepEqual(lines.duplicateIndices, [3]);
assert.equal(lines.remove(lines.duplicateIndices), [uri, '# comment', other].join('\r\n'));
assert.equal(lines.replace(2, uri), [uri, '# comment', uri, uri].join('\r\n'));
assert.throws(() => lines.replace(2, uri + '\n' + other), /单个/);
assert.equal(new ProfileDocument(uri + '\nproxies:').rows.length, 0);
assert.equal(new ProfileDocument('not a list').rows.length, 0);
assert.equal(new ProfileDocument('x'.repeat(1024 * 1024 + 1)).rows.length, 0);
console.log('PASS URI editing, CRLF preservation, raw fallback and safe large-document handling');

// Keep the graph intact across clean-up, duplicate, append and share. Exercising
// the portable document cannot read a cached endpoint login or provider URL.
const clean = new ProfileDocument(JSON.stringify({
  route: { final: 'proxy' }, outbounds: [
    {type:'selector',tag:'proxy',outbounds:['A','B','old'],default:'B'},
    {type:'socks',tag:'A',server:'a.invalid',server_port:1080},
    {tag:'B',server_port:1080,server:'a.invalid',type:'socks'},
    {type:'hinvalid',tag:'old'},
    {type:'trojan',tag:'main',server:'m.invalid',server_port:443,detour:'B',tls:{enabled:true}},
    {type:'trojan',tag:'weak',server:'m.invalid',server_port:443,tls:{enabled:true,insecure:true}},
    {type:'trojan',tag:'pinned',server:'m.invalid',server_port:443,tls:{enabled:true,insecure:true,certificate_sha256:['pin']}},
    null
  ], endpoints:[{type:'wireguard',tag:'ep',peers:[]}]
}));
assert.deepEqual([...clean.duplicates], [[2,1]]);
assert.deepEqual(clean.unsafe,[1,2,5]);
assert.deepEqual(clean.unreadable,[3,7]);
const removed = clean.removals(true,true,true);
assert.deepEqual(removed.sort(),[2,3,5,7]);
const after = JSON.parse(clean.remove(removed,true));
assert.deepEqual(after.outbounds[0].outbounds,['A']);
assert.equal(after.outbounds[0].default,'A');
assert.equal(after.outbounds[2].detour,'A');
assert.equal(after.endpoints[0].tag,'ep');
const savedNode = JSON.parse(clean.single(clean.rows.find(row=>row.name==='main')));
assert.deepEqual(savedNode.outbounds.map(item=>item.tag),['main','B']);
assert.equal(savedNode.route,undefined);
assert.equal(savedNode.endpoints,undefined);
const isolated = new ProfileDocument(JSON.stringify(savedNode));
const merged = JSON.parse(isolated.append(isolated));
assert.deepEqual(merged.outbounds.map(item=>item.tag),['main','B','main (2)','B (2)']);
assert.equal(merged.outbounds[2].detour,'B (2)');
assert.equal(merged.outbounds[0].detour,'B');
assert.equal(JSON.parse(isolated.duplicate(isolated.rows[0])).outbounds[1].tag,'main (2)');
const ep = clean.rows.find(row=>row.name==='ep');
assert.equal(JSON.parse(clean.single(ep)).endpoints[0].tag,'ep');
assert.equal(JSON.parse(clean.replace(ep.index,ep.text.replace('"ep"','"ep2"'))).endpoints[0].tag,'ep2');
const oneGroup = new ProfileDocument(JSON.stringify({outbounds:[a,{type:'selector',tag:'s',outbounds:['A']}]}));
assert.deepEqual(oneGroup.removals(false,true,false),[]);
const detourGroup = new ProfileDocument(JSON.stringify({
  proxies:[{...clash,name:'main','dialer-proxy':'alternates'},clash,{...clash,name:'other'}],
  'proxy-groups':[{name:'alternates',type:'select',proxies:['first','DIRECT']}]
}));
const oneClash = JSON.parse(detourGroup.single({...detourGroup.rows[0]}));
assert.deepEqual(oneClash.proxies.map(n=>n.name),['main','first']);
assert.deepEqual(oneClash['proxy-groups'][0].proxies,['first','DIRECT']);
const cleanPin = new ProfileDocument(JSON.stringify({outbounds:[{
  type:'trojan',tag:'tls',tls:{enabled:true,insecure:true,certificate_sha256:[],certificate_public_key_sha256:['pin']}
},{type:'fallback',outbounds:['tls']},null]}));
assert.deepEqual(cleanPin.unreadable,[2]);
assert.deepEqual(cleanPin.unsafe,[]);
assert.equal(JSON.parse(cleanPin.replace(2,JSON.stringify(a))).outbounds[2].tag,'A');
assert.equal(new ProfileDocument(lines.append(lines)).rows.length,6);
console.log('PASS import, dependency-aware cleanup, endpoint and node-only export, collision-free append');

const { PROTOCOLS, SCHEMA, STRUCTURED } = kits['./ProtocolSchema'];
const samples = [];
assert.equal(PROTOCOLS.length, 11);
const credentials = {
  tag: '新节点', name: '新节点', server: 'test.invalid', uuid: '11111111-2222-4333-8444-555555555555',
  password: 'test:+/=', psk: 'test-only', username: 'local', auth_str: 'auth', 'q.auth': 'auth'
};
const {publicKey} = require('node:crypto').generateKeyPairSync('ed25519');
const wire = Buffer.concat([Buffer.from('0000000b','hex'), Buffer.from('ssh-ed25519'), Buffer.from('00000020','hex'),
  Buffer.from(publicKey.export({format:'jwk'}).x,'base64url')]);
credentials.host_key = 'ssh-ed25519 ' + wire.toString('base64');
function create(protocol, format) {
  const form = new ProtocolDraft(format);
  form.select(protocol);
  assert.equal(form.protocol, protocol);
  assert.equal(form.available, true);
  for (const [k, v] of Object.entries(credentials)) form.set(k, v);
  if (protocol === 'openvpn-client') form.set('tls', JSON.stringify({peer_fingerprint:'cd'.repeat(32)}));
  if (protocol === 'hysteria') {
    form.set('auth-str', 'auth');
    for (const key of ['up_mbps', 'down_mbps', 'up', 'down', 'q.upmbps', 'q.downmbps']) {
      if (format !== 'json' || key.includes('_')) form.set(key, '40');
    }
  }
  return form;
}
for (const format of ['json', 'link', 'clash']) {
  const choices = new ProtocolDraft(format).protocols();
  assert.deepEqual(choices, PROTOCOLS.filter(name => format !== 'clash' || name !== 'snell')
    .concat(format === 'json' ? ['wireguard', 'openvpn-client', 'sstp-client', 'awg', ...STRUCTURED] : []));
  for (const protocol of choices) {
    const entry = create(protocol, format);
    if (protocol === 'wireguard' || protocol === 'awg') {
      const key = Buffer.alloc(32, 120).toString('base64');
      entry.set('private_key', key);
      entry.set('address', '10.0.0.1/32');
      entry.set('peers', JSON.stringify([{address:'peer.invalid', port:5432, public_key:key, allowed_ips:['0.0.0.0/0']}]));
      if (protocol === 'awg') entry.set('awg', '{"jc":2,"jmin":10,"jmax":40}');
      const parsed = JSON.parse(entry.render());
      if (protocol === 'awg') assert.equal(parsed.awg.jc, 2);
      assert.deepEqual(parsed.address, ['10.0.0.1/32']);
      assert.equal(parsed.peers[0].address, 'peer.invalid');
      samples.push({ protocol, format, content: JSON.stringify({endpoints:[parsed]}) });
      continue;
    }
    const result = entry.render();
    const profile = protocol.endsWith('-client') ? '{"endpoints":[' + result + ']}' :
      format === 'json' ? '{"outbounds":[' + result + ']}' :
      format === 'clash' ? '{"proxies":[' + result + ']}' : result;
    samples.push({ protocol, format, content: profile });
    const model = new ProfileDocument(profile);
    assert.equal(model.format, format);
    assert.equal(model.rows.length, 1, protocol);
    const row = model.rows[0];
    const reopened = new ProtocolDraft(format, row.protocol, row.text);
    assert.equal(reopened.protocol, protocol);
    assert.equal(reopened.name, '新节点', format + '/' + protocol);
    assert.equal(reopened.value('server'), 'test.invalid');
    assert.equal(reopened.changed, false);
    assert.equal(reopened.render(), row.text);
    reopened.set('server', '[2001:db8::1]');
    const updatedModel = new ProfileDocument(model.replace(0, reopened.render()));
    const updated = new ProtocolDraft(format, row.protocol, updatedModel.rows[0].text);
    assert.equal(updated.value('server'), '2001:db8::1', protocol);
    assert.equal(updated.value('password'), reopened.value('password'));
    assert.equal(updated.value('psk'), reopened.value('psk'));
    assert.ok(updated.items('基本').some(f => f.key === 'server'));
  }
}
console.log('PASS create, edit and reopen 20 JSON, 11 link and 10 Clash JSON protocols');
const unpinned = create('ssh','json');
unpinned.set('host_key','');
assert.throws(() => unpinned.render(), /主机公钥/);

const originalOutbound = {
  type: 'vless', tag: '初始', server: 'test.invalid', server_port: 443, uuid: credentials.uuid,
  tls: { enabled: true, server_name: 'old.invalid', alpn: ['h2'], future: 3 },
  transport: { type: 'ws', headers: { Host: 'orig.invalid' }, path: '/before' },
  untouched: { extra: [1, '2'] }, domain_resolver: 'dns'
};
const draft = new ProtocolDraft('json', 'vless', JSON.stringify(originalOutbound));
assert.equal(draft.value('domain_resolver.server'), 'dns');
draft.set('tls.server_name', 'new.invalid');
draft.set('tls.alpn', 'h2\nhttp/1.1\n');
draft.set('tls.utls.enabled', 'true');
draft.set('tls.utls.fingerprint', 'chrome');
draft.set('tls.reality.enabled', 'true');
assert.throws(() => draft.render(), /公钥/);
draft.set('tls.reality.public_key', 'example');
draft.set('transport.headers', '{');
assert.throws(() => draft.render(), /JSON/);
draft.set('transport.headers', '{"Host":["new.invalid"]}');
draft.set('transport.path', '/after');
draft.set('multiplex.enabled', 'true');
draft.set('multiplex.max_connections', '4');
draft.set('multiplex.max_streams', '10');
assert.throws(() => draft.render(), /只能/);
draft.set('multiplex.max_streams', '');
draft.set('connect_timeout', '300');
assert.throws(() => draft.render(), /时长/);
draft.set('connect_timeout', '1m0.5s');
draft.set('__proto__.injected', 'x');
draft.set('detour', 'x');
const updatedDraft = JSON.parse(draft.render());
assert.deepEqual(updatedDraft, {
  ...originalOutbound, detour: 'x',
  tls: { enabled: true, server_name: 'new.invalid', alpn: ['h2', 'http/1.1'], future: 3,
    utls: { enabled: true, fingerprint: 'chrome' }, reality: { enabled: true, public_key: 'example' } },
  transport: { type: 'ws', headers: { Host: ['new.invalid'] }, path: '/after' },
  multiplex: { enabled: true, max_connections: 4 }, connect_timeout: '1m0.5s'
});
draft.set('transport.type', 'grpc');
draft.set('transport.service_name', 'service');
assert.deepEqual(JSON.parse(draft.render()).transport, { type: 'grpc', service_name: 'service' });
draft.set('transport.type', '');
assert.equal(JSON.parse(draft.render()).transport, undefined);
draft.set('domain_resolver.timeout', '3s');
assert.deepEqual(JSON.parse(draft.render()).domain_resolver, { server: 'dns', timeout: '3s' });
assert.equal(Object.prototype.injected, undefined);
for (const type of SCHEMA.transport[0].options) {
  const form = create('vless', 'json');
  form.set('transport.type', type);
  const keys = form.sections().flatMap(g => form.items(g).map(f => f.key));
  for (const field of SCHEMA['transport.' + type]) assert.ok(keys.includes(field.key), field.key);
  assert.deepEqual(JSON.parse(form.render()).transport, { type });
}
assert.equal(SCHEMA.transport[0].options.length, 9);
const reality = create('vless', 'json');
reality.set('tls.reality.enabled', 'true');
reality.set('tls.reality.public_key', 'example');
const vision = JSON.parse(reality.render());
assert.equal(vision.flow, 'xtls-rprx-vision');
assert.equal(vision.tls.utls.fingerprint, 'chrome');
assert.equal(vision.tls.enabled, true);
const hy1 = create('hysteria', 'json');
hy1.set('up_mbps', '0');
assert.throws(() => hy1.render(), /上行/);
const pending = create('vless', 'json');
pending.set('server_port', '8443');
pending.set('transport.type', 'ws');
pending.set('transport.path', '/keep');
pending.select('socks');
assert.equal(pending.value('server_port'), '8443');
assert.equal(pending.value('uuid'), '');
pending.select('vless');
assert.equal(pending.value('uuid'), credentials.uuid);
assert.equal(pending.value('transport.path'), '/keep');
samples.push({ protocol: 'vless', format: 'ws', content: '{"outbounds":[' + pending.render() + ']}' });
assert.throws(() => edit.replace(-1, JSON.stringify(b)), /已存在/);
const invalid = create('socks', 'json');
for (const port of ['0', '65536', '-42', '', '42.5']) {
  invalid.set('server_port', port);
  assert.throws(() => invalid.render(), /端口/);
}
invalid.set('server_port', '1080');
invalid.set('server', 'https://one.invalid');
assert.throws(() => invalid.render(), /服务器/);
const snell = create('snell', 'json');
snell.set('obfs_mode', 'tls');
snell.set('version', '6');
snell.set('mode', 'default');
assert.equal(JSON.parse(snell.render()).obfs_mode, undefined);
const hy = create('hysteria2', 'json');
hy.set('obfs.type', 'gecko');
hy.set('obfs.password', 'example');
hy.set('obfs.min_packet_size', '64');
hy.set('server_ports', '8443:8444\n9000:9999');
assert.deepEqual(JSON.parse(hy.render()).obfs, { type: 'gecko', password: 'example', min_packet_size: 64 });
hy.set('server_ports', '9999:999');
assert.throws(() => hy.render(), /范围/);
const hopping = create('hysteria2', 'json');
hopping.set('server_ports', '443\n20000-30000');
assert.deepEqual(JSON.parse(hopping.render()).server_ports, ['443:443', '20000:30000']);
samples.push({ protocol: 'hysteria2', format: 'hopping', content: '{"outbounds":[' + hopping.render() + ']}' });
const hoppingLink = create('hysteria2', 'link');
hoppingLink.set('server_port', '443,20000:30000');
assert.match(hoppingLink.render(), /:443,20000-30000/);
samples.push({ protocol: 'hysteria2', format: 'hopping-link', content: hoppingLink.render() });
console.log('PASS nested TLS, transport, multiplex, Hysteria hopping, dial settings, bounds and lossless updates');

const custom = 'vless://' + credentials.uuid + '@[2001:db8::1]:8443/?type=ws&path=%2Fx&' +
  'security=tls&allowInsecure=1&custom=a%2Fb&custom=q+q#Test%20Link';
const link = new ProtocolDraft('link', 'vless', custom);
assert.equal(link.value('q.path'), '/x');
assert.equal(link.value('q.insecure'), 'true');
link.set('q.insecure', 'false');
link.set('q.path', '/new?x=y');
link.set('tag', '改名');
assert.equal(link.render(), 'vless://' + credentials.uuid + '@[2001:db8::1]:8443/?type=ws&security=tls&' +
  'custom=a%2Fb&custom=q+q&path=%2Fnew%3Fx%3Dy&insecure=0#%E6%94%B9%E5%90%8D');
const wrapper = new ProfileDocument(Buffer.from('# label\r\n' + custom).toString('base64'));
assert.equal(wrapper.rows[0].name, 'Test Link');
assert.equal(Buffer.from(wrapper.replace(1, link.render()), 'base64').toString(), '# label\r\n' + link.render());
const vmObject = { v: '2', ps: 'vm', add: 'test.invalid', id: credentials.uuid, port: 1234,
  aid: '0', net: 'ws', type: 'none', tls: 'tls', extra: { keep: true } };
const vm = new ProtocolDraft('link', 'vmess', 'vmess://' + Buffer.from(JSON.stringify(vmObject)).toString('base64'));
vm.set('server_port', '2345');
vm.set('q.type', 'grpc');
assert.deepEqual(JSON.parse(Buffer.from(vm.render().slice(8), 'base64').toString()),
  { ...vmObject, port: 2345, net: 'grpc' });
const legacySS = 'ss://' + Buffer.from('aes-256-gcm:pw/:+@test.invalid:1234').toString('base64');
const ss = new ProtocolDraft('link', 'ss', legacySS);
assert.equal(ss.value('password'), 'pw/:+');
ss.set('password', 'new');
assert.equal(Buffer.from(ss.render().slice(5), 'base64').toString(), 'aes-256-gcm:new@test.invalid:1234');
assert.equal(new ProtocolDraft('link', 'vmess', 'vmess://bad').available, false);
assert.equal(new ProtocolDraft('json', 'unsupported', '{"type":"unsupported"}').available, false);
console.log('PASS escaped IPv6 links, repeated query parameters, Base64 wrappers, VMess and legacy Shadowsocks');

if (process.argv.includes('--core')) {
  const core = path.join(__dirname, '../upstream/hiddify-core-v6.2.1');
  const tags = fs.readFileSync(path.join(core, 'Makefile'), 'utf8').match(/^CORE_TAGS=([\w,]+)/m)[1] +
    ',with_openvpn,with_sstp,with_masque';
  const local = path.join(process.env.LOCALAPPDATA || '', 'HarmonyOS/Hiddify/go');
  const env = { ...process.env, GOENV: 'off', GOWORK: 'off', GOTOOLCHAIN: 'local',
    GOFLAGS: '', CGO_ENABLED: '0', GOPROXY: 'off' };
  if (fs.existsSync(path.join(local, 'bin/go.exe'))) env.GOROOT = local;
  const go = env.GOROOT ? path.join(env.GOROOT, 'bin/go') : 'go';
  const check = require('node:child_process').spawnSync(go, ['run', '-mod=readonly', '-trimpath',
    '-buildvcs=false', '-p=4', '-tags', tags, '-ldflags', '-checklinkname=0',
    path.join(__dirname, 'protocol-forms/verify.go')], {
    cwd: core, env, input: JSON.stringify(samples), encoding: 'utf8', windowsHide: true
  });
  if (check.error) throw check.error;
  process.stdout.write(check.stderr);
  assert.equal(check.status, 0);
}

// Use the same actions called by the ArkUI header, without opening a native window.
const detail = fs.readFileSync(path.join(__dirname,
  '../entry/src/main/ets/components/HdyProfileDetails.ets'), 'utf8');
const methods = ['setContent', 'undo', 'filter', 'hours', 'auth', 'changed', 'save', 'nodeChanged',
  'editNode', 'applyDraft', 'back', 'confirmUnlock', 'nodeSource', 'append', 'nodeMenu', 'cleanup', 'cleaning'].map(name => {
    const match = detail.match(new RegExp('^  private (?:async )?' + name + '\\([\\s\\S]*?^  }', 'm'));
    assert.ok(match, name);
    return match[0];
  });
const actions = ts.transpileModule('export class Actions {\n' + methods.join('\n') + '\n}', {
  compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
}).outputText;
async function testingActions() {
  const ui = {};
  const DetailPage = { Profile: 0, Share: 1, Raw: 2, Nodes: 3, Node: 4, Filter: 5, NodeShare: 6, Clean: 7 };
  const { emptyFilter, normalizedFilter } = load('ProfileFilter');
  let scans = [{ text: uri }], pastes = [JSON.stringify({ outbounds: [b] })];
  const protectedContent = value => value.includes('henc://');
  const core = {
    async readPaste() { return pastes; },
    async command(data) {
      const request = JSON.parse(data);
      assert.equal(request.op,'editDocument');
      assert.equal(request.content,uri);
      return JSON.stringify({code:0,document:JSON.stringify({outbounds:[a]})});
    }
  };
  const { appendNodes } = load('EditorImport', {
    'libhiddify.so': {default:core}, './ProfileDocument': {ProfileDocument},
    './Subscription': {checkSize() {}, unwrapImport:value=>value, protectedContent}
  });
  new Function('exports', 'DetailPage', 'ProfileDocument', 'MAX_INTERVAL_HOURS', 'authError',
    'normalizedFilter', 'emptyFilter', 'ProtocolDraft', 'core', 'scanProfile', 'profileText', 'appendNodes',
    'protectedContent', actions)(ui, DetailPage, ProfileDocument, 8760, () => '', normalizedFilter, emptyFilter,
      ProtocolDraft, core, async () => scans, values => values[0], appendNodes, protectedContent);
  const saved = [];
  const form = Object.assign(new ui.Actions(), {
    label: 'profile', profile: { name: 'profile', intervalHours: 0, hasAuth: true },
    original, enabledUpdate: true, interval: '0', usingAuth: true, editAuth: false,
    rules: emptyFilter(), originalRules: JSON.stringify(emptyFilter()), hintKeys: [],
    move(page) { this.page = page; }, hint(message) { this.last = message; },
    discard(done) { this.confirm = done; }, async onSave(...args) { saved.push(args); return true; }
  });
  form.setContent(original);
  {
    const blank = '{"outbounds":[]}';
    const fresh = Object.assign(new ui.Actions(), {
      label:'', profile:{name:'', intervalHours:-1}, original:blank, creating:true, history:[],
      hintKeys:[], originalRules:JSON.stringify(emptyFilter()), rules:emptyFilter(),
      move:form.move, hint:form.hint, discard:form.discard, onSave:form.onSave
    });
    fresh.setContent(blank, false);
    for (const protocol of ['http', 'ssh', 'juicity']) {
      fresh.editNode();
      assert.equal(fresh.nodeForm.available,true);
      fresh.nodeForm = create(protocol,'json');
      fresh.nodeForm.set('tag', protocol);
      fresh.applyDraft();
    }
    assert.equal(saved.length,0);
    assert.equal(fresh.nodeRows.length, 3);
    fresh.undo();
    assert.equal(fresh.nodeRows.length, 2);
    await fresh.save();
    assert.equal(saved[0][0],'http');
    assert.equal(JSON.parse(saved[0][1]).outbounds.length,2);
    saved.length = 0;
    console.log('PASS add several protocols and undo before the first local profile save');
  }
  // An ArkUI builder can retain its first primitive arguments across taps.
  // The checkbox and row must both read the current component state.
  const problem = detail.slice(detail.indexOf('  problem('), detail.indexOf('  cleanPage('));
  assert.match(problem, /Checkbox\(\).select\(this.cleaning\(key\)\)/);
  const onTap = problem.match(/\.onClick\(\(\): void => \{([\s\S]*?)\n    \}\)/);
  const toggle = new Function('key', onTap[1]).bind(form);
  for (const key of ['copies', 'unsafe', 'unreadable']) {
    const before = !!form.cleaning(key);
    toggle(key);
    assert.equal(form.cleaning(key), !before);
    toggle(key);
    assert.equal(form.cleaning(key), before);
  }
  form.converted = false;
  form.setContent(JSON.stringify({outbounds: [a]}));
  form.converted = true;
  form.setContent(JSON.stringify({outbounds: [a,b]}));
  form.undo();
  assert.equal(form.converted, true);
  form.undo();
  assert.equal(form.converted, false);
  assert.equal(form.content, original);
  form.editNode(form.nodeRows[0]);
  form.applyDraft();
  assert.equal(form.page, DetailPage.Nodes);
  assert.equal(form.changed(), false);
  assert.equal(form.content, original);
  form.editNode();
  assert.equal(form.nodeChanged(), false);
  form.nodeForm.select('socks');
  form.nodeForm.set('tag', 'local');
  form.nodeForm.set('server', 'test.invalid');
  form.nodeSource();
  assert.equal(form.structured, false);
  assert.equal(JSON.parse(form.draft).server_port, 1080);
  form.applyDraft();
  assert.equal(form.page, DetailPage.Nodes);
  assert.equal(form.nodeRows.length, 4);
  assert.equal(form.undoAvailable, true);
  form.undo();
  assert.equal(form.content, original);
  assert.equal(form.undoAvailable, false);
  form.active = true;
  form.getUIContext = () => ({ getHostContext() { return {}; } });
  await form.append(false);
  assert.equal(form.nodeRows.length,4);
  form.undo();
  await form.append(true);
  assert.equal(form.nodeRows.length,4);
  form.undo();
  scans = [];
  await form.append(true);
  pastes = ['henc://protected'];
  await form.append(false);
  assert.equal(form.content,original);
  form.cleanCopies = true;
  form.cleanup();
  assert.equal(form.nodeRows.length,1);
  form.undo();
  form.nodeMenu('copy',form.nodeRows[0]);
  assert.equal(form.nodeRows.length,4);
  form.undo();
  form.nodeMenu('share',form.nodeRows[0]);
  assert.deepEqual(JSON.parse(form.shareBody),{outbounds:[a]});
  form.back();
  assert.equal(form.shareBody,'');
  assert.equal(form.page,DetailPage.Nodes);
  assert.equal(form.content,original);
  console.log('PASS editor scan, paste, cancellation, restricted input, clean, copy, share and undo');
  form.setContent(original);
  form.editNode(form.nodeRows[0]);
  form.nodeForm.set('tag', 'unsaved');
  form.back();
  assert.equal(form.page, DetailPage.Node);
  form.confirm();
  assert.equal(form.page, DetailPage.Nodes);
  assert.equal(form.content, original);
  form.label = ' renamed ';
  form.interval = '8761';
  await form.save();
  assert.match(form.last, /8760/);
  assert.equal(saved.length, 0);
  form.interval = '48';
  await form.save();
  assert.deepEqual(saved.pop(), ['renamed', original, 48, undefined, emptyFilter(), undefined]);
  form.usingAuth = false;
  form.enabledUpdate = false;
  await form.save();
  assert.deepEqual(saved.pop(), ['renamed', original, -1, { username: '', password: '' }, emptyFilter(), undefined]);
  form.profile.hints = {enabled: []};
  form.hintKeys = ['keepTop'];
  await form.save();
  assert.deepEqual(saved.pop()[5], ['keepTop']);
  form.hintKeys = [];
  delete form.profile.hints;
  console.log('PASS unmodified nodes, draft discard, interval limits and credential retention/removal');
  form.page = DetailPage.Filter;
  form.ruleDraft = { ...emptyFilter(), keepNames: ['US,CA', 'US,CA'], dropDuplicates: true };
  form.applyDraft();
  assert.equal(form.page, DetailPage.Profile);
  assert.deepEqual(form.rules.keepNames, ['US,CA']);
  await form.save();
  assert.deepEqual(saved.pop()[4], { ...emptyFilter(), keepNames: ['US,CA'], dropDuplicates: true });
  form.page = DetailPage.Filter;
  form.ruleDraft = emptyFilter();
  form.applyDraft();
  await form.save();
  assert.deepEqual(saved.pop()[4], emptyFilter());
  form.restricted = true;
  await form.save();
  assert.equal(saved.pop()[4], undefined);
  console.log('PASS save, reset and protect per-profile filters without modifying source content');
  Object.assign(form, { active: true, changed: () => false, unlockPassword: 'example',
    getUIContext() { return { getFocusController: () => ({ clearFocus() {} }),
      showAlertDialog: opts => { this.confirmUnlockDialog = opts; } }; },
    onUnlock(value) { assert.equal(this.unlockPassword, ''); this.unlocked = value; }
  });
  form.confirmUnlock();
  assert.equal(form.confirmUnlockDialog, undefined);
  form.profile.protectedConfig = true;
  form.confirmUnlock();
  assert.match(form.confirmUnlockDialog.message, /明文/);
  assert.equal(form.unlocked, undefined);
  form.confirmUnlockDialog.secondaryButton.action();
  assert.equal(form.unlocked, 'example');
  assert.equal(form.unlockPassword, '');
  console.log('PASS restricted-profile confirmation and immediate password clearing');
}

async function testingShare() {
  let shared, clipboard, pickerName, written = [], closed = 0, fail = false, cancel = false;
  const cleanups = [], removed = [];
  const uuid = 'a'.repeat(36);
  const output = load('ProfileOutput', {
    timer: (fn,ms) => cleanups.push({fn,ms}),
    '@kit.ArkTS': { util: { generateRandomUUID:()=>uuid, TextEncoder: { create: () => ({ encodeInto: text => Buffer.from(text) }) } } },
    '@kit.ArkData': { uniformTypeDescriptor: { UniformDataType: { FILE:'file', HYPERLINK: 'link', PLAIN_TEXT: 'text' } } },
    '@kit.BasicServicesKit': { pasteboard: {
      MIMETYPE_TEXT_PLAIN: 'plain', ShareOption: { LOCALDEVICE: 1 },
      createData(type, text) {
        return { text, getProperty: () => ({}), setProperty(value) { this.property = value; } };
      },
      getSystemPasteboard: () => ({ async setData(data) { clipboard = data; } })
    } },
    '@kit.ScanKit': { scanCore: { ScanType: { QR_CODE: 11 } }, generateBarcode: {
      ErrorCorrectionLevel: { LEVEL_M: 1 }, createBarcode: async bytes => Buffer.from(bytes).toString()
    } },
    '@kit.ShareKit': { systemShare: {
      SelectionMode: { SINGLE: 0 },
      SharedData: class { constructor(record) { this.record = record; } },
      ShareController: class {
        constructor(data) { this.data = data; }
        async show() { shared = this.data.record; }
      }
    } },
    '@kit.CoreFileKit': {
      fileUri: {getUriFromPath:path=>'file://'+path},
      picker: { DocumentViewPicker: class {
        async save(options) { pickerName = options.newFileNames[0]; return cancel ? [] : ['chosen']; }
      } },
      fileIo: {
        OpenMode: { WRITE_ONLY: 1, TRUNC: 2, CREATE:4 },
        async open(uri, mode) {
          if (mode === 7) assert.match(uri,/^\/private\/hdy-outgoing\/\d{13}-a{36}\/Hiddify\.(json|html)$/);
          else {assert.equal(uri,'chosen'); assert.equal(mode,3);}
          return {fd:4};
        },
        async mkdir(dir){ assert.match(dir,/^\/private\/hdy-outgoing\//); },
        async rmdir(dir){ removed.push(dir); },
        async listFile(){ return ['1234567890123-' + uuid,'../secret', 'tmp']; },
        async write(fd, bytes) {
          if (fail) return 0;
          const part = Buffer.from(bytes).subarray(0, 5);
          written.push(part);
          return part.length;
        },
        async close() { ++closed; }
      }
    }
  });
  const link = 'https://test.invalid/' + 'a'.repeat(510) + '中文';
  assert.equal(await output.profileQr(link), link);
  await assert.rejects(output.profileQr('测'.repeat(750)), /过长/);
  await assert.rejects(output.profileQr('a'.repeat(2049)), /过长/);
  await output.copyProfileText(link);
  assert.equal(clipboard.text, link);
  assert.equal(clipboard.property.shareOption, 1);
  await output.shareProfileText({}, link, true);
  assert.equal(shared.utd, 'link');
  assert.equal(shared.content, link);
  await output.shareProfileText({}, original, false);
  assert.equal(shared.utd, 'text');
  assert.equal(shared.content, original);
  console.log('PASS QR capacity and no truncation, local clipboard and share types');
  const json = '{"label":"测试节点"}';
  assert.equal(await output.exportProfileFile({}, json), true);
  assert.equal(pickerName, 'Hiddify.json');
  assert.equal(Buffer.concat(written).toString(), json);
  cancel = true;
  assert.equal(await output.exportProfileFile({}, uri), false);
  assert.equal(closed, 1);
  cancel = false;
  fail = true;
  await assert.rejects(output.exportProfileFile({}, uri), /文件/);
  assert.equal(closed, 2);
  console.log('PASS UTF-8 partial writes, cancellation, errors and handle cleanup');
  assert.equal(output.profileShareLink('https://sub.invalid/p?a=1#Old', '中文 / #'),
    'https://sub.invalid/p?a=1#' + encodeURIComponent('中文 / #'));
  const sample = '{"x" : 9007199254740993, "name":"A   B", "line":"a\\nb"}';
  assert.equal(output.compactQrText(sample), '{"x":9007199254740993,"name":"A   B","line":"a\\nb"}');
  assert.equal(output.compactQrText('[Interface]\nPrivateKey = fixture'), '[Interface]\nPrivateKey = fixture');
  const ctx = {cacheDir:'/private'};
  await assert.rejects(output.shareTextFile(ctx,json,'../outside.txt'), /文件名/);
  await assert.rejects(output.shareTextFile(ctx,json,'Hiddify.json'), /分享文件/);
  assert.equal(removed.length,1);
  fail = false;
  await output.shareTextFile(ctx,'<p>test</p>','Hiddify.html');
  assert.equal(shared.utd,'file');
  assert.equal(shared.content,undefined);
  assert.match(shared.uri,/^file:\/\/\/private\/hdy-outgoing\/\d{13}-a{36}\/Hiddify.html$/);
  assert.equal(cleanups.length,1);
  assert.equal(cleanups[0].ms,300000);
  cleanups[0].fn();
  await output.clearExpiredShares(ctx);
  assert.equal(removed.length,3);
  assert.ok(removed.every(path => path.startsWith('/private/hdy-outgoing/') && !path.includes('..')));
  console.log('PASS titled links, lossless compact QR, private file handoff and stale cache cleanup');
}
testingActions().then(testingShare).catch(error => { console.error(error); process.exitCode = 1; });
