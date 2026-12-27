// Run Use-DevEco.ps1 first. Mock NetworkKit and the N-API boundary. Read only the
// public SRS fixtures exercised by native/test/routing_windows.go, never the network.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const main = path.join(__dirname, '../entry/src/main');
const settings = {};
new Function('exports', 'require', ts.transpileModule(fs.readFileSync(path.join(main,
  'ets/settings/SettingsStore.ets'), 'utf8'), {
  compilerOptions: {target:ts.ScriptTarget.ES2021,module:ts.ModuleKind.CommonJS}
}).outputText)(settings, () => ({}));
const js = ts.transpileModule(fs.readFileSync(path.join(main, 'ets/settings/RuleDownload.ets'), 'utf8'), {
  compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS }
}).outputText;
const primary = 'hiddify/hiddify-geo';
const supplemental = 'SagerNet/sing-geosite';
const repos = [primary, supplemental];
const meta = repo => 'https://api.github.com/repos/' + repo + '/git/ref/heads/rule-set';
const first = 'a'.repeat(40);
const second = 'b'.repeat(40);
const previous = first + '+' + second;
const rawUrl = (repo, commit, suffix) => 'https://raw.githubusercontent.com/' + repo + '/' + commit + '/' + suffix;
const fixtures = [
  ['cn', 0, 'country/geosite-cn.srs', 'geosite-cn.srs'],
  ['cn', 0, 'country/geoip-cn.srs', 'geoip-cn.srs'],
  ['cn', 1, 'geosite-cn.srs', 'geosite-cn-extra.srs'],
  ['ads', 0, 'block/geosite-category-ads-all.srs', 'geosite-ads.srs'],
  ['ads', 1, 'geosite-category-ads-all.srs', 'geosite-ads-extra.srs'],
  ...['geosite-malware','geosite-phishing','geosite-cryptominers','geoip-malware','geoip-phishing']
    .map(name => ['ads', 0, 'block/'+name+'.srs', name+'.srs']),
  ...['ir','ru','af','br','id','tr'].flatMap(key => (['ir','ru'].includes(key) ? ['geosite','geoip'] : ['geoip'])
    .map(prefix => [key, 0, 'country/'+prefix+'-'+key+'.srs', prefix+'-'+key+'.srs'])),
  ['system', 1, 'geosite-huawei.srs', 'geosite-huawei.srs']
].map(([group, repo, suffix, name]) => ({
  group, repo, suffix, name, bytes: fs.readFileSync(path.join(main, 'resources/rawfile/hdy-rules', name))
}));
const buffer = bytes => Uint8Array.from(Buffer.from(bytes)).buffer;
const json = data => buffer(JSON.stringify(data));
const ref = sha => ({ ref: 'refs/heads/rule-set', object: { type: 'commit', sha, url: 'https://untrusted.invalid/' } });
const limit = 12 * 1024 * 1024;
const secret = 'private-fixture-error';

function fixture() {
  const state = { heads: [first, second], requested: [], released: 0, checked: [] };
  const http = {
    RequestMethod: { GET: 'GET' }, HttpDataType: { ARRAY_BUFFER: 3 },
    createHttp() {
      if (state.creationFails) throw Error(secret);
      return {
        async request(url, opts) {
          const index = state.requested.length;
          state.requested.push({ url, opts });
          if (state.failAt === index) {
            if (state.code) throw { code: state.code, message: secret };
            return { responseCode: state.status ?? 200, result: state.result ?? buffer(secret) };
          }
          const repo = repos.findIndex(r => meta(r) === url);
          if (repo >= 0) return { responseCode: 200, result: json(ref(state.heads[repo])) };
          const item = fixtures.find(f => url === rawUrl(repos[f.repo], state.heads[f.repo], f.suffix));
          return { responseCode: item ? 200 : 404, result: item ? buffer(item.bytes) : buffer(secret) };
        },
        destroy() {
          state.released++;
          if (state.closeFails) throw Error(secret);
        }
      };
    }
  };
  const core = { async validateRules(data, binary) {
    state.checked.push({ data, binary });
    if (state.checked.length === state.rejectAt) throw Error(secret);
    if (state.checked.length === state.badAt) return 0;
    return 1;
  } };
  const kits = {
    './SettingsStore': settings,
    '@kit.ArkTS': { util: { TextDecoder: { create: encoding => ({
      decodeToString: bytes => new TextDecoder(encoding).decode(bytes)
    }) } } },
    '@kit.NetworkKit': { http },
    'libhiddify.so': { default: core }
  };
  const api = {};
  new Function('exports', 'require', js)(api, key => kits[key]);
  state.download = api.downloadRules;
  state.verify = () => {
    assert.equal(state.released, state.requested.length);
    for (const { url, opts } of state.requested) {
      assert.match(url, /^https:\/\/(api\.github\.com|raw\.githubusercontent\.com)\//);
      assert.doesNotMatch(url, /untrusted|private-fixture-error/);
      assert.equal(opts.method, 'GET');
      assert.equal(opts.maxRedirects, 0);
      assert.equal(opts.usingCache, false);
      assert.equal(opts.maxLimit, url.startsWith('https://api.') ? 16384 : limit);
      assert.equal(opts.expectDataType, 3);
      assert.equal(opts.connectTimeout, 10000);
      assert.equal(opts.readTimeout, 20000);
      assert.ok(opts.header['User-Agent']);
      assert.doesNotMatch(JSON.stringify(opts.header), /cookie|authorization|hwid/i);
    }
    for (const call of state.checked) assert.equal(call.binary, true);
  };
  return state;
}

async function versions() {
  for (const group of ['cn', 'ads']) {
    const unchanged = fixture();
    assert.deepEqual(await unchanged.download(group, previous), { revision: previous, files: [] });
    assert.deepEqual(unchanged.requested.map(r => r.url), repos.map(meta));
    assert.equal(unchanged.checked.length, 0);
    unchanged.verify();

    for (const changed of [-1, 0, 1]) {
      const t = fixture();
      if (changed >= 0) t.heads[changed] = 'c'.repeat(40);
      const download = await t.download(group, changed === -1 ? '' : previous);
      const files = fixtures.filter(f => f.group === group);
      assert.equal(download.revision, t.heads.join('+'));
      assert.deepEqual(download.files.map(f => f.name), files.map(f => f.name));
      assert.deepEqual(t.requested.map(r => r.url), [
        ...repos.map(meta), ...files.map(f => rawUrl(repos[f.repo], t.heads[f.repo], f.suffix))
      ]);
      assert.equal(t.checked.length, files.length);
      files.forEach((file, i) => {
        assert.equal(t.checked[i].data, download.files[i].data);
        assert.deepEqual(Buffer.from(download.files[i].data), file.bytes);
      });
      t.verify();
    }
  }
  const t = fixture();
  await assert.rejects(t.download('../ads', ''), /不支持/);
  assert.equal(t.requested.length, 0);
  await t.download('cn', 'https://untrusted.invalid/' + secret);
  t.verify();
  for (const group of ['system', 'ir','ru','af','br','id','tr']) {
    const t = fixture();
    const index = group === 'system' ? 1 : 0;
    const expected = fixtures.filter(file => file.group === group);
    const download = await t.download(group,'');
    assert.equal(download.revision, t.heads[index]);
    assert.deepEqual(t.requested.map(r => r.url),[meta(repos[index]),
      ...expected.map(f => rawUrl(repos[index],t.heads[index],f.suffix))]);
    assert.deepEqual(download.files.map(f => f.name), expected.map(f => f.name));
    assert.equal(t.checked.length,expected.length);
    t.verify();
  }
  assert.deepEqual([...settings.BUILTIN_FILES].sort(),fixtures.map(f => f.name).sort());
  console.log('PASS per-group snapshots, unchanged heads, either repo changed, 19 exact paths and byte payloads');
}

async function failed(opts, message, count) {
  const t = Object.assign(fixture(), opts);
  await assert.rejects(t.download('cn', ''), error => {
    assert.match(error.message, message);
    assert.doesNotMatch(error.message, /private-fixture-error|github|untrusted\.invalid/i);
    return true;
  });
  assert.equal(t.requested.length, count, 'no retry or partial publication on error');
  t.verify();
  return t;
}

async function failures() {
  for (const result of [
    new ArrayBuffer(0), new ArrayBuffer(16385), buffer('<html>' + secret), json(null), json({}),
    json({ ...ref(first), ref: 'refs/heads/main' }), json({ ...ref(first), object: { type: 'tag', sha: first } }),
    json(ref('0'.repeat(40))), json(ref('z'.repeat(40))), json(ref('a'.repeat(39))),
    json(ref(first + '/' + secret)), json(ref([first]))
  ]) {
    await failed({ failAt: 1, result }, /版本/, 2);
  }
  await failed({ creationFails: true }, /网络/, 0);
  await failed({ failAt: 0, code: 2300028, closeFails: true }, /超时/, 1);
  await failed({ failAt: 0, status: 403 }, /访问受限/, 1);
  await failed({ failAt: 0, status: 429 }, /访问受限/, 1);
  await failed({ failAt: 1, status: 404 }, /版本/, 2);
  await failed({ failAt: 0, status: 302 }, /重定向/, 1);
  await failed({ failAt: 2, code: 2300047 }, /重定向/, 3);
  await failed({ failAt: 2, code: 2300060 }, /证书/, 3);
  await failed({ failAt: 2, code: 2300063 }, /12 MiB/, 3);
  await failed({ failAt: 2, code: 2300007 }, /网络/, 3);
  await failed({ failAt: 4, status: 503 }, /下载失败/, 5);
  console.log('PASS strict ref validation, bounded GET, TLS, status, redirects, rate limits, timeout and redaction');
  for (const result of [
    secret, new ArrayBuffer(0), new ArrayBuffer(limit + 1), buffer('<html>' + secret), buffer('SRS'),
    buffer([83, 82, 83, 1]), buffer([83, 82, 83, 0, 42]), json({ version: 3, rules: [] })
  ]) {
    const t = await failed({ failAt: 2, result }, /无效|12 MiB/, 3);
    assert.equal(t.checked.length, 0);
  }
  await failed({ badAt: 1 }, /无效/, 3);
  await failed({ rejectAt: 2 }, /无效/, 4);
  await failed({ badAt: 3 }, /无效/, 5);
  console.log('PASS HTML, empty, oversized, malformed SRS and Go validator rejection abort the whole group');
}

versions().then(failures).catch(error => { console.error(error); process.exitCode = 1; });
