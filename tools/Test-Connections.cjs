// Run after tools/harmonyos-windows/scripts/Use-DevEco.ps1. The IPC clock is
// deterministic and the connections here are synthetic. No device is needed.
const assert = require('node:assert/strict');
const path = require('node:path');
const fs = require('node:fs');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const source = fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/components/ConnectionFeed.ets'), 'utf8');
const js = ts.transpileModule(source, {
  compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
}).outputText;
const flush = () => new Promise(resolve => setImmediate(resolve));
const id = n => '01234567-89ab-cdef-0123-' + String(n).padStart(12, '0');
const row = n => ({
  id: id(n), network: 'tcp', inbound: 'vpn', inboundType: 'tun', source: '172.19.0.1:5678',
  original: '192.0.2.1:443', destination: '192.0.2.2:443', host: 'example.invalid', protocol: 'tls',
  rule: '', process: 'local.test', chain: ['proxy', 'auto', 'node:0'], startedAt: Date.now(),
  upload: 11, download: 33, uploadSpeed: 42, downloadSpeed: 345
});
const page = (first, count, matched = count, total = matched) => JSON.stringify({
  code: 0, connections: {items: Array.from({length: count}, (_, i) => row(first + i)),
    matched, total, uploadTotal: 1000, downloadTotal: 2000}
});
function deferred() {
  let resolve;
  const promise = new Promise(done => { resolve = done; });
  return { resolve, promise };
}
function fixture() {
  const api = {};
  let seq = 0, failures = 0;
  const requests = [], replies = [], views = [], timers = new Map();
  new Function('exports', 'setTimeout', 'clearTimeout', js)(api,
    (fn, delay) => { timers.set(++seq, {fn, delay}); return seq; },
    token => timers.delete(token));
  const feed = new api.ConnectionFeed(async raw => {
    requests.push(JSON.parse(raw));
    return await replies.shift();
  }, state => views.push(state), () => ++failures);
  return { api, feed, requests, replies, views, timers, get failures() {return failures;},
    get state() {return views.at(-1);},
    async tick(delay) {
      assert.equal(timers.size, 1, 'expected one timer');
      const [[token, timer]] = timers;
      assert.equal(timer.delay, delay);
      timers.delete(token);
      timer.fn();
      await flush();
    }
  };
}

async function check(name, run) {
  const f = fixture();
  await run(f);
  f.feed.setActive(false);
  assert.equal(f.timers.size, 0);
  console.log('PASS ' + name);
}

(async () => {
  await check('node indexes, fixed hop, masked tags and application path display', ({api}) => {
    assert.equal(api.chainLabel(['proxy', 'auto', 'node:1', 'chain'], ['US', 'JP'], 'Relay'),
      '代理 → 自动选择 → JP → Relay');
    assert.equal(api.chainLabel(['direct', 'warp', 'psiphon', 'node:4'], []), '直连 → WARP → Psiphon → 节点 5');
    assert.equal(api.chainLabel(['foo §hide§', '§hidden§', 'chain'], []), 'foo → 固定节点');
    assert.equal(api.connectionProgram('C:\\apps\\browser.exe'), 'browser.exe');
    assert.equal(api.connectionProgram('/bin/worker/'), 'worker');
    assert.equal(api.connectionProgram('UID 1023'), 'UID 1023');
    assert.equal(api.connectionTime(-1), '');
    assert.equal(api.connectionTime(new Date(2026, 11, 10, 9, 12, 4).getTime()), '09:12:04');
  });

  await check('first load, 1 s refresh, disabled owners and empty list', async f => {
    f.replies.push(page(0, 2), page(0, 0));
    f.feed.setActive(true);
    assert.equal(f.state.status, 'loading');
    await flush();
    assert.deepEqual(f.requests, [{op: 'connections', query: '', offset: 0, limit: 60, owners: false}]);
    assert.equal(f.state.page.items[0].process, '');
    assert.equal(f.state.page.downloadTotal, 2000);
    await f.tick(1000);
    assert.equal(f.state.status, 'ready');
    assert.equal(f.state.page.items.length, 0);
    f.feed.setActive(false);
    assert.equal(f.state.status, 'idle');
    assert.equal(f.state.page, undefined);
    assert.equal(f.timers.size, 0);
  });

  await check('typing while waiting suppresses stale results and sends only last query', async f => {
    const pending = deferred();
    f.replies.push(pending.promise, page(4, 1, 1, 5));
    f.feed.setActive(true);
    f.feed.search('ignored');
    f.feed.search('  新节点   ');
    await f.tick(200);
    assert.equal(f.requests.length, 1);
    pending.resolve(page(0, 5));
    await flush();
    assert.equal(f.state.status, 'loading');
    await f.tick(0);
    assert.equal(f.requests.at(-1).query, '新节点');
    assert.equal(f.state.page.items[0].id, id(4));
    assert.equal(f.state.page.matched, 1);
    assert.equal(f.state.page.total, 5);
  });

  await check('owners opt-in, loss of foreground, reconnect and late reply', async f => {
    const pending = deferred();
    f.replies.push(page(0, 1), page(1, 1), pending.promise, page(2, 1));
    f.feed.setActive(true);
    await flush();
    f.feed.setOwners(true);
    await flush();
    assert.equal(f.state.page.items[0].process, 'local.test');
    assert.equal(f.requests[1].owners, true);
    await f.tick(1000);
    f.feed.setActive(false);
    assert.equal(f.state.page, undefined);
    f.feed.setOwners(false);
    f.feed.setActive(true);
    pending.resolve(page(7, 1));
    await flush();
    await f.tick(0);
    assert.equal(f.state.page.items[0].id, id(2));
    assert.equal(f.state.page.items[0].process, '');
    assert.equal(f.requests.at(-1).owners, false);
  });

  await check('byte-limited pages, back, and last page shrinking during polling', async f => {
    f.replies.push(page(0, 44, 137), page(44, 60, 137), page(0, 60, 137),
      page(60, 60, 137), page(120, 17, 137), page(0, 0, 18), page(0, 18));
    f.feed.setActive(true);
    await flush();
    f.feed.move(1);
    await flush();
    assert.equal(f.requests.at(-1).offset, 44);
    f.feed.move(-1);
    await flush();
    assert.equal(f.requests.at(-1).offset, 0);
    f.feed.move(1);
    await flush();
    f.feed.move(1);
    await flush();
    assert.equal(f.state.offset, 120);
    await f.tick(1000);
    await f.tick(0);
    assert.equal(f.state.offset, 0);
    assert.equal(f.state.page.matched, 18);
    f.feed.move(1);
    assert.equal(f.requests.length, 7);
  });

  await check('single close, duplicate suppression, stale query and refresh after failure', async f => {
    const close = deferred();
    f.replies.push(page(0, 3), close.promise, page(9, 1), '{"code":20}', page(9, 1));
    f.feed.setActive(true);
    await flush();
    await f.feed.close(id(7));
    assert.equal(f.requests.length, 1);
    const done = f.feed.close(id(2));
    assert.equal(f.state.closing, id(2));
    await f.feed.close(id(2));
    f.feed.search('new');
    assert.equal(f.requests.length, 2);
    assert.deepEqual(f.requests[1], {op: 'closeConnection', id: id(2)});
    close.resolve('{"code":0}');
    await done;
    await flush();
    assert.equal(f.requests[2].query, 'new');
    await f.feed.close(id(9));
    await flush();
    assert.equal(f.failures, 1);
    assert.equal(f.state.closing, '');
    assert.equal(f.state.page.items[0].id, id(9));
  });

  await check('dismissed session cannot close a newer VPN, close-all includes hidden matches', async f => {
    f.replies.push(page(1, 2), page(2, 1), page(0, 0, 0, 4), '{"code":0}', page(0, 0));
    f.feed.setActive(true);
    await flush();
    const previous = f.feed.closeAllAction();
    f.feed.setActive(false);
    f.feed.setActive(true);
    await flush();
    previous();
    assert.equal(f.requests.length, 2);
    f.feed.search('none');
    await f.tick(200);
    const close = f.feed.closeAllAction();
    close();
    await flush();
    assert.deepEqual(f.requests[3], {op: 'closeConnection', id: 'all'});
    assert.equal(f.state.page.total, 0);
  });

  await check('invalid rows fail closed, bounded backoff, immediate retry', async f => {
    f.replies.push('not json', '{"code":20}', page(0, 61), page(0, 1).replace(id(0), 'all'),
      page(0, 2).replace(id(0), id(1)), page(0, 1).replace('"upload":11', '"upload":-5'), page(1, 1));
    f.feed.setActive(true);
    await flush();
    for (const delay of [2000, 4000, 8000, 16000, 30000]) {
      assert.equal(f.state.status, 'error');
      assert.equal(f.state.page, undefined);
      await f.tick(delay);
    }
    assert.equal(f.state.status, 'error');
    f.feed.move(0);
    await flush();
    assert.equal(f.state.status, 'ready');
    assert.equal(f.state.page.items[0].id, id(1));
  });
})().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
