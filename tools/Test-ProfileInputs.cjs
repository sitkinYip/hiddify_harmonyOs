// PowerShell: & .\tools\harmonyos-windows\scripts\Use-DevEco.ps1
//             node .\tools\Test-ProfileInputs.cjs
// Only reads project sources and SDK TypeScript. All file contents, URIs,
// scan results and grants below are synthetic. Nothing goes to a network.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const z = require('node:zlib');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const root = path.join(__dirname, '../entry/src/main');
const files = new Map(), signals = [];
let byFrame = false, released = 0;
let capable = true, photos = [], reads = 0, closes = 0, selected = [], qr = [], cancelled = false;
const ctx = {};
const zlib = {
  createZip: () => ({
    inflateInit2(stream, bits) { assert.equal(bits, -15); return 0; },
    inflate(stream, finish) {
      assert.equal(finish, 4);
      const content = z.inflateRawSync(Buffer.from(stream.nextIn), { maxOutputLength: stream.availableOut });
      new Uint8Array(stream.nextOut).set(content);
      this.state = { totalIn: stream.availableIn, totalOut: content.length };
      return 1;
    },
    getZStream() { return this.state; },
    inflateEnd() { return 0; }
  }),
  createChecksum: () => ({ crc32: (crc, data) => z.crc32(Buffer.from(data), crc) }),
  ReturnStatus: { OK: 0, STREAM_END: 1 },
  CompressFlushMode: { FINISH: 4 }
};
const fileIo = {
  OpenMode: { READ_ONLY: 0 },
  open(uri) {
    const data = files.get(uri);
    if (!data) throw Error('PRIVATE: ' + uri);
    ++reads;
    return { fd: { data, offset: 0 } };
  },
  stat(fd) { return { size: fd.data.length, isFile: () => true }; },
  read(fd, block) {
    const part = fd.data.subarray(fd.offset, fd.offset + Math.min(5017, block.byteLength));
    fd.offset += part.length;
    new Uint8Array(block).set(part);
    return part.length;
  },
  close() { ++closes; }
};
const kits = {
  '@kit.ImageKit': { image: {
    PixelMapFormat: {RGBA_8888: 3, NV21: 8},
    createImageSource() {
      return {
        getImageInfo: () => ({size:{width:101,height:103}}),
        createPixelMapUsingAllocator(opts) {
          assert.deepEqual(opts.desiredSize, {width:100,height:102});
          return {convertPixelFormat: n => assert.equal(n,8), getImageInfo: () => ({size:opts.desiredSize}),
            getPixelBytesNumber: () => 15300,
            readPixelsToBuffer: buffer => assert.equal(buffer.byteLength,15300),
            release: () => { released++; }};
        },
        release: () => { released++; }
      };
    }
  } },
  '@kit.BasicServicesKit': { zlib },
  '@kit.ArkTS': { util: { TextDecoder: { create: () => ({
    decodeToString: bytes => new TextDecoder().decode(bytes)
  }) } } },
  '@kit.CoreFileKit': { fileIo, picker: { DocumentViewPicker: class {
    select(opts) { assert.equal(opts.maxSelectNumber, 16); return selected; }
  } } },
  '@kit.ScanKit': {
    scanCore: { ScanType: { QR_CODE: 11 } },
    scanBarcode: { startScanForResult(context, opts) {
      assert.equal(context, ctx);
      assert.deepEqual(opts.scanTypes, [11]);
      assert.ok(opts.enableAlbum);
      if (cancelled) throw { code: 1000500002 };
      return { originalValue: qr[0] };
    } },
    detectBarcode: { ImageFormat:{NV21:0}, decodeImage(input) {
      assert.equal(input.format,0); assert.equal(input.byteBuffer.byteLength,15300);
      return {scanResults: qr.map(originalValue => ({originalValue}))};
    }, decode({ uri }) {
      assert.ok(uri.startsWith('file://'));
      if (byFrame) throw Error('format not supported by URI decoder');
      return qr.map(originalValue => ({ originalValue }));
    } }
  },
  '@kit.MediaLibraryKit': { photoAccessHelper: {
    PhotoViewPicker: class { select() { return { photoUris: photos }; } },
    PhotoViewMIMETypes: { IMAGE_TYPE: 'image/*' }
  } }
};
function load(name) {
  const src = fs.readFileSync(path.join(root, 'ets/profiles', name + '.ets'), 'utf8');
  const { outputText, diagnostics } = ts.transpileModule(src, {
    compilerOptions: { target: ts.ScriptTarget.ES2021, module: ts.ModuleKind.CommonJS },
    reportDiagnostics: true
  });
  assert.equal(diagnostics?.length ?? 0, 0);
  const out = {};
  new Function('exports', 'require', 'canIUse', 'AppStorage', outputText)(out, id => {
    assert.ok(id in kits, id);
    return kits[id];
  }, () => capable, { setOrCreate: (name, count) => signals.push([name, count]) });
  return out;
}
kits['./ProfileFiles'] = load('ProfileFiles');
const { scanProfile, normalizeProfileLink: normalize, receiveProfileWant: incoming, consumeIncoming: take,
  pickProfiles: pick } = load('ProfileInputs');
const source = 'https://profiles.invalid/demo?query=a%2Bb+xyz&flag=1';
const encoded = encodeURIComponent(source);
const single = text => [{ name: '', text, subscriptionLink: true }];

// A regular ZIP: local file headers, central directory and end record.
function zip(members) {
  const bodies = [], directory = [];
  let offset = 0;
  for (const [file, value, method = 8, invalid = false] of members) {
    const name = Buffer.from(file), data = Buffer.from(value);
    const bytes = method === 8 ? z.deflateRawSync(data) : data;
    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(method, 8);
    local.writeUInt32LE(invalid ? 0 : z.crc32(data), 14);
    local.writeUInt32LE(bytes.length, 18);
    local.writeUInt32LE(data.length, 22);
    local.writeUInt16LE(name.length, 26);
    bodies.push(local, name, bytes);
    const record = Buffer.alloc(46);
    record.writeUInt32LE(0x02014b50);
    local.copy(record, 6, 4, 30);
    record.writeUInt32LE(offset, 42);
    directory.push(record, name);
    offset += local.length + name.length + bytes.length;
  }
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50);
  end.writeUInt16LE(members.length, 8);
  end.writeUInt16LE(members.length, 10);
  end.writeUInt32LE(Buffer.concat(directory).length, 12);
  end.writeUInt32LE(offset, 16);
  return Buffer.concat([...bodies, ...directory, end]);
}

async function run() {
  const moduleData = JSON.parse(fs.readFileSync(path.join(root, 'module.json5'), 'utf8')).module;
  const app = moduleData.abilities.find(a => a.name === 'EntryAbility');
  assert.equal(app.launchType, 'singleton');
  const links = app.skills.flatMap(s => s.uris ?? []);
  for (const scheme of ['hiddify', 'v2ray', 'v2rayn', 'v2rayng', 'clash', 'clashmeta', 'sing-box']) {
    assert.ok(links.some(link => link.scheme === scheme));
    const link = scheme + '://install-config?url=' + encoded + '&name=Preview#Fallback';
    assert.equal(normalize(link), source + '#Preview');
  }
  assert.ok(!links.some(link => ['http', 'https'].includes(link.scheme)));
  assert.ok(!moduleData.requestPermissions.some(p => /CAMERA|READ_IMAGE|READ_MEDIA/.test(p.name)));
  assert.equal(normalize(source), source);
  assert.equal(normalize('hiddify://import/' + source + '#A'), source + '#A');
  assert.equal(normalize('hiddify://install-config/' + encoded), source);
  for (const prefix of ['henc://','hiddify-enc:','gz://','zstd://']) {
    const value = prefix + 'Fixture-Data';
    assert.equal(normalize('hiddify://import/' + value + '#Label'), value);
    assert.equal(normalize('hiddify://import?url=' + encodeURIComponent(value)), value);
  }
  assert.equal(normalize('hiddify://import?url=' + encoded + '#A'), source + '#A');
  assert.equal(normalize('hiddify://import/ss://example.invalid:80#A'), 'ss://example.invalid:80#A');
  for (const invalid of ['clash://install-config', 'hiddify://import/ftp://bad', 'file:///sandbox',
    '<html>bad</html>', 'javascript:void(0)', 'data:text/html,invalid', 'intent://untrusted',
    'hiddify://import/file:///x', 'hiddify://import?url=%', 'hiddify://import?url=' + encoded + '%00']) {
    assert.throws(() => normalize(invalid), /导入链接无效/);
  }
  console.log('PASS import schemes, fragments, escaped URL parameters and registration');

  const action = 'ohos.want.action.viewData';
  for (const uri of ['https://untrusted.invalid', '/a.json', 'file:///data/private',
    'file://com.sitkinyip.hiddify/private.json', 'file://docs/../a', 'file://docs/%2e%2e/a',
    'file://docs/%252e%252e/a', 'file://other/b', 'file://media/Video/x']) {
    incoming({ action, uri });
  }
  assert.deepEqual(signals, []);
  incoming({ uri: 'hiddify://import/' + source });
  assert.deepEqual(signals, [['hdyIncoming', 1]]);
  assert.deepEqual(await take(), single(source));
  assert.deepEqual(await take(), []);
  assert.equal(reads, 0);
  console.log('PASS one-shot Want delivery and rejection of sandbox or malformed paths');

  capable = false;
  await assert.rejects(scanProfile(ctx, false), /不支持扫码/);
  capable = true;
  cancelled = true;
  assert.deepEqual(await scanProfile(ctx, false), []);
  cancelled = false;
  qr = ['hiddify://import/' + source];
  assert.deepEqual(await scanProfile(ctx, false), single(source));
  assert.deepEqual(await scanProfile(ctx, true), []);
  photos = ['file://media/Photo/1/qr.png'];
  qr.push(source, 'ss://example.invalid:80#A');
  assert.equal((await scanProfile(ctx, true)).length, 2);
  incoming({ action, uri: 'file://docs/storage/Users/currentUser/Download/qr.png' });
  assert.equal((await take()).length, 2);
  qr = [source, 'file:///PRIVATE_BAD', 'ss://example.invalid:80#A'];
  const mixedImage = await scanProfile(ctx, true);
  assert.equal(mixedImage.length, 3);
  assert.equal(mixedImage[0].text, source);
  assert.match(mixedImage[1].error, /链接无效/);
  assert.equal(mixedImage[1].text, '');
  assert.match(mixedImage[2].text, /^ss:/);
  qr = [];
  await assert.rejects(scanProfile(ctx, true), /二维码/);
  qr = ['<html>redirect</html>'];
  await assert.rejects(scanProfile(ctx, true), /导入链接无效/);
  await assert.rejects(scanProfile(ctx, false), /导入链接无效/);
  console.log('PASS camera, gallery, duplicates, unsupported devices, cancellation and image file opens');

  const doc = 'file://docs/storage/Users/currentUser/Download/';
  for (const type of ['com.microsoft.bmp','general.gif','com.sitkinyip.hiddify.webp']) {
    assert.ok(links.some(link => link.type === type && link.linkFeature === 'FileOpen'));
  }
  qr = ['hiddify://import/' + source];
  selected = ['QR.BMP', 'QR.gif', 'QR.WebP'].map(f => doc + f);
  assert.deepEqual((await pick(ctx)).map(item => [item.fileName,item.text,item.subscriptionLink]),
    ['QR.BMP','QR.gif','QR.WebP'].map(name => [name, source, true]));
  console.log('PASS BMP, GIF, WebP picker and wrapped QR sources');
  byFrame = true;
  selected.forEach(uri => files.set(uri,Buffer.alloc(100)));
  assert.equal((await pick(ctx)).filter(r => r.text === source).length,3);
  assert.equal(released,6);
  assert.equal(reads,closes);
  byFrame = false;
  console.log('PASS Image Kit first-frame path, NV21 bytes and handle release');
  selected = [];
  const file = doc + 'Demo%20Profile.txt';
  files.set(file, Buffer.from('\ufeff' + source + '\n'));
  incoming({ action, uri: file });
  assert.deepEqual(await take(), [{ name: 'Demo Profile', text: source }]);
  incoming({ action, uri: file });
  incoming({ action, uri: file });
  incoming({ action, uri: 'hiddify://import/' + source });
  incoming({ action, uri: 'clash://invalid' });
  const batch = await take();
  assert.equal(batch.length, 3);
  assert.equal(batch.filter(x => x.error).length, 1);
  assert.equal(batch.filter(x => x.text === source).length, 2);
  assert.deepEqual(await take(), []);
  assert.deepEqual(await pick(ctx), []);
  files.set(doc + 'long.yaml', Buffer.from('X'.repeat(68000)));
  selected = [file, doc + 'missing', doc + 'long.yaml'];
  const result = await pick(ctx);
  assert.deepEqual(result.map(item => item.fileName), ['Demo Profile.txt', 'missing', 'long.yaml']);
  assert.equal(result[0].text, source);
  assert.equal(result[1].text, '');
  assert.equal(result[1].error, '无法读取文件，请重新选择');
  assert.equal(result[2].text.length, 68000);
  selected = [doc + 'large.json'];
  files.set(selected[0], Buffer.alloc(8 * 1024 * 1024 + 1));
  await assert.rejects(pick(ctx), /8 MB/);
  assert.equal(reads, closes);
  selected = [doc + 'website.txt'];
  files.set(selected[0], Buffer.from('<html>redirect</html>'));
  await assert.rejects(pick(ctx), /文件内容是网页/);
  incoming({ action, uri: selected[0] });
  incoming({ uri: 'hiddify://import/' + source });
  const mix = await take();
  assert.equal(mix[0].text, source);
  assert.equal(mix[1].fileName, 'website.txt');
  assert.match(mix[1].error, /文件内容是网页/);
  files.set(doc + 'broken.txt', Buffer.from('hiddify://import/file:///PRIVATE'));
  selected = [file, doc + 'broken.txt'];
  const malformed = await pick(ctx);
  assert.match(malformed[1].error, /链接无效/);
  assert.doesNotMatch(JSON.stringify(malformed[1]), /PRIVATE/);
  console.log('PASS partial reads, picker cancellation, multi-file failure isolation and size limits');

  const archive = doc + 'Demo.zip';
  selected = [archive];
  // Python zipfile.ZipFile on a non-seekable stream, ZIP_DEFLATED. Although
  // the local header has no sizes, the descriptor and directory contain them.
  const standard = Buffer.from('UEsDBBQACAAIAAAAIVAAAAAAAAAAAAAAAAARAAAAcHJvZmlsZXMvZGVtby50eHQrzk/OLja10tc3NDLXMwBC' +
    'QytLZf+0tJzMvFQAUEsHCAeo6GQcAAAAHAAAAFBLAQIUABQACAAIAAAAIVAHqOhkHAAAABwAAAARAAAAAAAAAAAAAACAAQAAAABwcm9' +
    'maWxlcy9kZW1vLnR4dFBLBQYAAAAAAQABAD8AAABbAAAAAAA=', 'base64');
  assert.equal(standard.readUInt32LE(0), 0x04034b50);
  assert.equal(standard.readUInt16LE(8), 8);
  assert.equal(standard.readUInt32LE(18), 0);
  assert.ok(standard.includes(Buffer.from([0x50, 0x4b, 0x07, 0x08])));
  files.set(archive, standard);
  assert.deepEqual(await pick(ctx), [{ name: 'Demo', text: 'socks5://127.0.0.1:9#Offline' }]);
  console.log('PASS Python ZIP DEFLATE with real PK header and trailing data descriptor');
  files.set(archive, zip([['__MACOSX/ignored', 'X'], ['._metadata', 'X'], ['folder/one.txt', 'first', 0],
    ['bad.txt', 'corrupted', 8, true], ['two.yaml', 'second'], ['too-large.txt', 'X'.repeat(262145)]]));
  assert.deepEqual(await pick(ctx), [{ name: 'Demo', text: 'first\n#===\nsecond' }]);
  files.set(archive, zip([['ignored.txt', 'corrupted', 8, true]]));
  await assert.rejects(pick(ctx), /压缩包/);
  files.set(archive, Buffer.from('PK'));
  await assert.rejects(pick(ctx), /压缩包/);
  files.set(archive, zip(Array.from({ length: 34 }, (_, i) => [i + '.txt', 'X'.repeat(250000)])));
  await assert.rejects(pick(ctx), /8 MB/);
  assert.equal(reads, closes);
  console.log('PASS bounded ZIP merge, raw DEFLATE, CRC, metadata and damaged members');
}
run().catch(error => { console.error(error); process.exitCode = 1; });
