// Run Use-DevEco.ps1, then node tools/Test-TvTransfer.cjs. Only loopback may receive test data.
const assert = require('node:assert/strict');
const http = require('node:http');
const net = require('node:net');
const fs = require('node:fs');
const path = require('node:path');
const { once } = require('node:events');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));

const source = 'https://example.invalid/test?one=+=&two=测试%20#link';
const file = name => fs.readFileSync(path.join(__dirname, '../entry/src/main/ets', name + '.ets'), 'utf8');
const compile = text => ts.transpileModule(text, {
  compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
}).outputText;
const state = { sockets: 0, binds: 0, closed: 0, frames: [], timeout: 10000, nets: ['other', 'cellular', 'vpn', 'wifi'] };
const testLan = { type: 'wifi', async bindSocket(client) {
  assert.ok(client.bound);
  state.binds++;
  client.onLan = true;
  if (state.waitBind) await state.waitBind;
} };
const connection = {
  NetBearType: { BEARER_WIFI: 'wifi', BEARER_ETHERNET: 'ethernet', BEARER_VPN: 'vpn' },
  async getAllNets() { return state.nets.map(type => type === 'wifi' ? testLan : { type }); },
  async getNetCapabilities({ type }) {
    if (type === 'other') throw new Error('network removed');
    return { bearerTypes: type === 'vpn' ? ['vpn', 'wifi'] : [type] };
  }
};

const socket = { constructTCPSocketInstance() {
  const client = new net.Socket();
  state.sockets++;
  return {
    on(event, cb) {
      if (event === 'message') client.on('data', data => cb({ message: Uint8Array.from(data).buffer }));
      else client.on(event, cb);
    },
    async bind(opt) {
      assert.deepEqual(opt, { address: '0.0.0.0', family: 1, port: 0 });
      this.bound = true;
    },
    async connect({ address, timeout }) {
      assert.ok(this.onLan);
      assert.equal(address.address, '127.0.0.1');
      assert.equal(timeout, 8000);
      client.connect(address.port, '127.0.0.1');
      await once(client, 'connect');
    },
    async send({ data }) { client.write(data); },
    async close() { state.closed++; client.destroy(); }
  };
} };

const impl = {};
const kits = {
  '@kit.NetworkKit': { connection, socket },
  '@kit.ArkTS': { util: { TextEncoder: { create: () => ({ encodeInto: s => Buffer.from(s) }) } } }
};
new Function('exports', 'require', 'setTimeout', compile(file('profiles/TvTransfer')))(
  impl, id => kits[id], (callback, timeout) => setTimeout(callback, Math.min(timeout, state.timeout)));
const { televisionTarget, TvTransfer, TransferResult: R } = impl;

function checkAddresses() {
  for (const ip of ['10.0.0.1', '172.16.0.1', '172.31.1.1', '192.168.0.1', '169.254.0.2',
    '[fd44:3::90]', '[fc00::4]', '[fe80::3]', '[::ffff:192.168.0.1]', '[::1]']) {
    assert.deepEqual(televisionTarget(' http://' + ip + ':41234/012345 '), {
      authority: ip + ':41234', address: ip.replace(/[\[\]]/g, ''), family: ip.startsWith('[') ? 2 : 1,
      port: 41234, code: '012345'
    });
  }
  for (const ip of ['example.invalid', '10.1', '0x7f000001', '2130706433', '010.0.0.1', '10.999.0.1', '0.0.0.0',
    '172.15.2.3', '172.32.2.3', '8.8.8.8', '100.64.0.1', '192.169.1.1', '[::]', '[::ffff:8.8.8.8]',
    '[fd44:3:::90]', '[fd44::3::90]', '[fd::]', '[fd22:3:4:5:6:7:8:9:1]', '[2001:db8::1]', '[fe80::1%25eth0]']) {
    assert.equal(televisionTarget(ip + ':80/000000'), undefined, ip);
  }
  const base = '10.1.2.3:55555/123456';
  for (const value of ['', 'https://' + base, 'http://user@' + base, 'http://' + base + '?', base + '#secret',
    base + '/', base + '1', base.slice(0, -1), base.replace('1', '%31'), base + '\r\nHost: 10.0.0.1',
    '10.1.2.3/123456', '10.1.2.3:0/123456', '10.1.2.3:65536/123456']) {
    assert.equal(televisionTarget(value), undefined, value);
  }
  console.log('PASS literal local IPs, exact six digits, malformed URLs, non-LAN addresses');
}

async function checkForm(address) {
  const component = file('components/HdyTvTransfer');
  const methods = component.slice(component.indexOf('  aboutToAppear()'), component.indexOf('  @Builder'));
  const helpers = component.slice(component.indexOf('function message'), component.indexOf('@Component'));
  let dialog;
  const scanBarcode = { async startScanForResult() { return { originalValue: state.scan }; } };
  const form = {};
  new Function('exports', 'canIUse', 'scanBarcode', 'scanCore', 'televisionTarget', 'TvTransfer', 'TransferResult',
    compile(helpers + '\nexport class Form {\n' + methods + '\n}'))(
    form, () => true, scanBarcode, { ScanType: { QR_CODE: 1 } }, televisionTarget, TvTransfer, R);
  const model = Object.assign(new form.Form(), {
    source, stage: '', address: '', feedback: '',
    getUIContext: () => ({ getHostContext() {}, showAlertDialog(data) { dialog = data; } })
  });
  model.aboutToAppear();
  const count = state.sockets;
  state.scan = 'https://example.invalid/not-a-tv';
  await model.scan();
  assert.equal(model.address, '');
  assert.ok(model.feedback);
  state.scan = 'http://' + address;
  await model.scan();
  assert.equal(model.address, address);
  model.confirm();
  assert.doesNotMatch(JSON.stringify(dialog), /example\.invalid|012345/);
  dialog.primaryButton.action();
  model.confirm();
  model.source += 'changed';
  dialog.secondaryButton.action();
  model.source = source;
  model.confirm();
  model.aboutToDisappear();
  dialog.secondaryButton.action();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(state.sockets, count, 'scanning and cancelled or stale dialogs must not send anything');
  model.aboutToAppear();
  model.confirm();
  state.code = 303;
  dialog.secondaryButton.action();
  dialog.secondaryButton.action();
  for (let i = 0; i < 100 && model.stage === 'sending'; i++) await new Promise(resolve => setTimeout(resolve, 10));
  assert.equal(model.stage, 'sent');
  assert.equal(model.address, '');
  assert.equal(state.sockets, count + 1);
  model.aboutToDisappear();
  console.log('PASS QR preview, explicit confirmation, cancellation, stale dialogs, repeated clicks');
}

async function main() {
  checkAddresses();
  const server = http.createServer(async (req, res) => {
    const chunks = [];
    for await (const chunk of req) chunks.push(chunk);
    const body = Buffer.concat(chunks).toString('utf8');
    state.frames.push({ method: req.method, url: req.url, headers: req.headers, body });
    if (!state.code) return;
    if (state.code === 303) res.setHeader('Location', '/012345?sent');
    res.writeHead(state.code).end('receiver');
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const host = '127.0.0.1:' + server.address().port;
  const address = host + '/012345';
  try {
    assert.equal(await new TvTransfer().send(host + '/0', source), R.InvalidAddress);
    assert.equal(await new TvTransfer().send(address, '{"outbounds":[]}'), R.InvalidLink);
    assert.equal(await new TvTransfer().send(address, source + '\r\nX: bad'), R.InvalidLink);
    assert.equal(await new TvTransfer().send(address, source + '字'.repeat(22000)), R.TooLarge);
    const all = state.nets;
    state.nets = ['other', 'cellular', 'vpn'];
    assert.equal(await new TvTransfer().send(address, source), R.NoNetwork);
    assert.equal(state.sockets, 0);
    state.nets = all;
    let release;
    state.waitBind = new Promise(resolve => { release = resolve; });
    const cancel = new TvTransfer();
    const pending = cancel.send(address, source);
    await new Promise(resolve => setImmediate(resolve));
    assert.equal(state.binds, 1);
    cancel.cancel();
    release();
    assert.equal(await pending, R.Cancelled);
    assert.equal(await cancel.send(address, source), R.Cancelled);
    state.waitBind = undefined;
    assert.equal(state.frames.length, 0);
    console.log('PASS source validation, UTF-8 byte limit, no LAN, VPN excluded, abort before connect');
    for (const [status, result] of [[303, R.Sent], [200, R.Sent], [404, R.Expired], [429, R.Busy], [413, R.TooLarge],
      [302, R.Unreachable], [500, R.Unreachable], [0, R.Unreachable]]) {
      state.code = status;
      state.timeout = status ? 10000 : 250;
      const transfer = new TvTransfer();
      assert.equal(await transfer.send(address, source), result);
      assert.equal(await transfer.send(address, source), R.Cancelled);
      assert.equal(state.frames.length, 1, 'no retry and no redirect');
      const { method, url, headers, body } = state.frames.pop();
      assert.equal(method, 'POST');
      assert.equal(url, '/012345');
      assert.equal(headers.host, host);
      assert.equal(headers['content-type'], 'application/x-www-form-urlencoded; charset=utf-8');
      assert.equal(Number(headers['content-length']), Buffer.byteLength(body));
      assert.deepEqual([...new URLSearchParams(body)], [['link', source]]);
    }
    console.log('PASS loopback POST, one form field, exact Host, statuses, redirects and timeout');
    state.timeout = 10000;
    await checkForm(address);
    assert.equal(state.sockets, state.closed);
  } finally {
    server.closeAllConnections();
    server.close();
  }
}
main().catch(error => { console.error(error); process.exitCode = 1; });
