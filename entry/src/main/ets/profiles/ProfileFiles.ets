import { util } from '@kit.ArkTS';
import { zlib } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import type { ProfileInput } from './ProfileInputs';

const FILE_LIMIT = 8 * 1024 * 1024;
const BATCH_LIMIT = 16 * 1024 * 1024;
const MEMBER_LIMIT = 256 * 1024;
const ZIP_LIMIT = 1024;
const ZIP_ERROR = '压缩包损坏或没有可读取的配置';
const SIZE_ERROR = '单个配置不能超过 8 MB，多文件合计不能超过 16 MB';
const READ_ERROR = '无法读取文件，请重新选择';
export const BAD_LINK = '导入链接无效，请检查订阅地址';
const PAGE_ERROR = '文件内容是网页，请选择配置文件';

function plainText(bytes: ArrayBuffer): string {
  const text = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(bytes)).replace(/^\uFEFF/, '');
  return text.includes('\0') ? '' : text.trim();
}

// Decode one raw DEFLATE stream into a caller-sized output. Never extract a
// pathname to disk, or ask the OS to expand an archive without a size bound.
async function inflateRaw(bytes: ArrayBuffer, size: number): Promise<ArrayBuffer> {
  const output = new ArrayBuffer(size + 1);
  const stream: zlib.ZStream = {
    nextIn: bytes, availableIn: bytes.byteLength, nextOut: output, availableOut: output.byteLength
  };
  try {
    const decoder = await zlib.createZip();
    if (await decoder.inflateInit2(stream, -15) !== zlib.ReturnStatus.OK) {
      throw new Error(ZIP_ERROR);
    }
    try {
      if (await decoder.inflate(stream, zlib.CompressFlushMode.FINISH) !== zlib.ReturnStatus.STREAM_END) {
        throw new Error(ZIP_ERROR);
      }
      const result = await decoder.getZStream();
      if (result.totalOut !== size || result.totalIn !== bytes.byteLength) {
        throw new Error(ZIP_ERROR);
      }
      return output.slice(0, size);
    } finally {
      await decoder.inflateEnd(stream);
    }
  } catch {
    throw new Error(ZIP_ERROR);
  }
}

function directoryEnd(data: DataView): number {
  const start = Math.max(0, data.byteLength - 65535 - 22);
  for (let i = data.byteLength - 22; i >= start; --i) {
    if (data.getUint32(i, true) === 0x06054b50 &&
      i + 22 + data.getUint16(i + 20, true) === data.byteLength) {
      return i;
    }
  }
  throw new Error(ZIP_ERROR);
}

interface FileBudget {
  remaining: number;
}

// Like Android v6.2.1, a ZIP is one profile. Ignore macOS metadata, encrypted
// files, unreadable members and oversized entries. Read from the central
// directory so archives with trailing data descriptors work as well.
async function zipProfile(bytes: ArrayBuffer, budget: FileBudget): Promise<string> {
  const data = new DataView(bytes);
  const end = directoryEnd(data);
  const entries = data.getUint16(end + 10, true);
  const directory = data.getUint32(end + 16, true);
  if (data.getUint32(end + 4, true) !== 0 || entries !== data.getUint16(end + 8, true) ||
    entries > ZIP_LIMIT || directory + data.getUint32(end + 12, true) !== end) {
    throw new Error(ZIP_ERROR);
  }
  const checksum = await zlib.createChecksum();
  const texts: string[] = [];
  let offset = directory;
  let expanded = 0;
  let compressed = 0;
  for (let entry = 0; entry < entries; ++entry) {
    if (offset + 46 > end || data.getUint32(offset, true) !== 0x02014b50) {
      throw new Error(ZIP_ERROR);
    }
    const flags = data.getUint16(offset + 8, true);
    const method = data.getUint16(offset + 10, true);
    const crc = data.getUint32(offset + 16, true);
    const length = data.getUint32(offset + 20, true);
    const size = data.getUint32(offset + 24, true);
    const nameSize = data.getUint16(offset + 28, true);
    const file = data.getUint32(offset + 42, true);
    const nameStart = offset + 46;
    offset = nameStart + nameSize + data.getUint16(offset + 30, true) + data.getUint16(offset + 32, true);
    if (offset > end) {
      throw new Error(ZIP_ERROR);
    }
    if ((flags & 1) || (method !== 0 && method !== 8) || !size || size > MEMBER_LIMIT ||
      !length || file + 30 > directory || !nameSize || nameSize > 1024) {
      continue;
    }
    const name = plainText(bytes.slice(nameStart, nameStart + nameSize)).replace(/\\/g, '/');
    if (!name || name.endsWith('/') || /(^|\/)(__MACOSX\/|\._|\.\.\/)/.test(name)) {
      continue;
    }
    const start = file + 30 + data.getUint16(file + 26, true) + data.getUint16(file + 28, true);
    if (data.getUint32(file, true) !== 0x04034b50 || data.getUint16(file + 8, true) !== method ||
      (data.getUint16(file + 6, true) & 1) || start + length > directory) {
      continue;
    }
    compressed += length;
    expanded += size + 6;
    if (compressed > directory || expanded > FILE_LIMIT || expanded > budget.remaining) {
      throw new Error(SIZE_ERROR);
    }
    try {
      const raw = bytes.slice(start, start + length);
      const uncompressed = method === 0 ? raw : await inflateRaw(raw, size);
      if (uncompressed.byteLength !== size || ((await checksum.crc32(0, uncompressed)) >>> 0) !== crc) {
        continue;
      }
      const text = plainText(uncompressed);
      if (text) {
        texts.push(text);
      }
    } catch {
      // A malformed member must not stop other profiles in the archive.
    }
  }
  if (!texts.length) {
    throw new Error(ZIP_ERROR);
  }
  budget.remaining -= expanded;
  return texts.join('\n#===\n');
}

async function readBytes(uri: string, budget: FileBudget): Promise<ArrayBuffer> {
  try {
    const file = await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
    try {
      const info = await fileIo.stat(file.fd);
      const size = info.size;
      if (!info.isFile() || size <= 0) {
        throw new Error(READ_ERROR);
      }
      if (size > FILE_LIMIT || size > budget.remaining) {
        throw new Error(SIZE_ERROR);
      }
      const bytes = new Uint8Array(size);
      let offset = 0;
      while (offset < size) {
        const part = new ArrayBuffer(Math.min(65536, size - offset));
        const count = await fileIo.read(file.fd, part);
        if (count <= 0) {
          throw new Error(READ_ERROR);
        }
        bytes.set(new Uint8Array(part, 0, count), offset);
        offset += count;
      }
      return bytes.buffer;
    } finally {
      await fileIo.close(file);
    }
  } catch (reason) {
    throw new Error((reason as Error).message === SIZE_ERROR ? SIZE_ERROR : READ_ERROR);
  }
}

function displayName(uri: string): string {
  const path = uri.split(/[?#]/)[0];
  try {
    return decodeURIComponent(path.substring(path.lastIndexOf('/') + 1))
      .replace(/[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]/g, '').trim();
  } catch {
    return '';
  }
}

export async function readProfileFiles(uris: string[], normalize: (text: string) => string,
  readImage: (uri: string) => Promise<ProfileInput[]>, mixed: boolean = false): Promise<ProfileInput[]> {
  if (uris.length > 16) {
    throw new Error('一次最多选择 16 个文件');
  }
  const result: ProfileInput[] = [];
  const reportEach = mixed || uris.length > 1;
  const budget: FileBudget = { remaining: BATCH_LIMIT };
  for (const uri of uris) {
    const fileName = displayName(uri);
    const name = fileName.replace(/\.[^.]+$/, '').substring(0, 80);
    try {
      if (/\.(png|jpe?g|bmp|gif|webp)$/i.test(fileName) || uri.startsWith('file://media/Photo/')) {
        const codes = await readImage(uri);
        for (let index = 0; index < codes.length; ++index) {
          const code = codes[index];
          code.fileName = codes.length > 1 ? fileName + ' · ' + (index + 1) : fileName;
          result.push(code);
        }
        continue;
      }
      const bytes = await readBytes(uri, budget);
      const archive = /\.zip$/i.test(fileName) ||
        (bytes.byteLength >= 4 && new DataView(bytes).getUint32(0, true) === 0x04034b50);
      const content = archive ? await zipProfile(bytes, budget) : plainText(bytes);
      if (!archive) {
        budget.remaining -= bytes.byteLength;
      }
      if (/^<\s*(?:!doctype\s+html|html\b)/i.test(content)) {
        throw new Error(PAGE_ERROR);
      }
      const text = normalize(content);
      if (!text) {
        throw new Error(READ_ERROR);
      }
      const input: ProfileInput = { name: name, text: text };
      if (/^https?:\/\//i.test(text) && !/^https?:\/\//i.test(content)) {
        input.subscriptionLink = true;
      }
      if (reportEach) {
        input.fileName = fileName;
      }
      result.push(input);
    } catch (reason) {
      const detail = (reason as Error)?.message;
      const message = [SIZE_ERROR, ZIP_ERROR, BAD_LINK, PAGE_ERROR, '未识别到二维码', '当前设备不支持扫码']
        .includes(detail) ? detail : READ_ERROR;
      if (!reportEach) {
        throw new Error(message);
      }
      result.push({ name: name, fileName: fileName, text: '', error: message });
    }
  }
  return result;
}
