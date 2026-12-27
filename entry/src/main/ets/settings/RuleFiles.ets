import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { fileIo, picker } from '@kit.CoreFileKit';
import { http } from '@kit.NetworkKit';
import core from 'libhiddify.so';
import { AppSettings, RuleSet, validTarget } from './SettingsStore';

const LIMIT = 12 * 1024 * 1024;
const INVALID = '请选择有效的 sing-box 域名或 IP 规则集（JSON 或 SRS，最大 12 MB）';

export async function ruleFolder(context: common.Context): Promise<string> {
  const dir = context.filesDir + '/rules';
  try {
    if (!await fileIo.access(dir)) {
      await fileIo.mkdir(dir, true);
    }
  } catch {
    throw new Error('无法创建规则目录');
  }
  return dir;
}

export async function writeAtomic(path: string, data: ArrayBuffer): Promise<void> {
  const temp = path + '.' + util.generateRandomUUID() + '.tmp';
  try {
    const file = await fileIo.open(temp, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY);
    try {
      let offset = 0;
      while (offset < data.byteLength) {
        const n = await fileIo.write(file.fd, offset ? data.slice(offset) : data);
        if (n <= 0) {
          throw new Error('无法写入规则集');
        }
        offset += n;
      }
      await fileIo.fsync(file.fd);
    } finally {
      await fileIo.close(file);
    }
    await fileIo.rename(temp, path);
  } catch {
    try {
      await fileIo.unlink(temp);
    } catch {
      // No temporary file if open failed.
    }
    throw new Error('无法保存规则集，请检查存储空间');
  }
}

// Both the VPN extension and the foreground tester can start first. Publish
// only complete files, including during simultaneous cold starts.
export async function ensureRules(context: common.Context, config: AppSettings): Promise<void> {
  const names: string[] = [];
  if (config.cnDirect || config.rules?.some(rule => rule.enabled && rule.ruleSets?.some(file => file.includes('-cn')))) {
    names.push('geosite-cn.srs', 'geoip-cn.srs', 'geosite-cn-extra.srs');
  }
  if (config.blockAds || config.rules?.some(rule => rule.enabled && rule.ruleSets?.some(file => file.includes('-ads')))) {
    names.push('geosite-ads.srs', 'geosite-ads-extra.srs');
  }
  if (names.length === 0) {
    return;
  }
  try {
    const dir = await ruleFolder(context);
    for (const name of names) {
      const path = dir + '/' + name;
      const marker = path + (name.endsWith('-extra.srs') ? '.e3b748b8' : '.567707f1');
      if (!await fileIo.access(marker) || !await fileIo.access(path) || (await fileIo.stat(path)).size <= 0) {
        const bytes = await context.resourceManager.getRawFileContent('hdy-rules/' + name);
        await writeAtomic(path, bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength));
        await writeAtomic(marker, new ArrayBuffer(1));
      }
    }
  } catch {
    throw new Error('无法载入内置规则集，请检查存储空间后重试');
  }
}

async function readFile(uri: string): Promise<ArrayBuffer> {
  try {
    const file = await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
    try {
      const info = await fileIo.stat(file.fd);
      if (!info.isFile() || info.size <= 0 || info.size > LIMIT) {
        throw new Error(INVALID);
      }
      const result = new Uint8Array(info.size);
      let offset = 0;
      while (offset < result.length) {
        const chunk = new ArrayBuffer(Math.min(65536, result.length - offset));
        const count = await fileIo.read(file.fd, chunk);
        if (count < 1) {
          throw new Error(INVALID);
        }
        result.set(new Uint8Array(chunk, 0, count), offset);
        offset += count;
      }
      return result.buffer;
    } finally {
      await fileIo.close(file);
    }
  } catch {
    throw new Error(INVALID);
  }
}

async function fetchRules(url: string): Promise<ArrayBuffer> {
  if (!validTarget(url)) {
    throw new Error('请输入 HTTPS 规则集地址');
  }
  const request = http.createHttp();
  try {
    const result = await request.request(url, {
      method: http.RequestMethod.GET, usingCache: false, maxLimit: LIMIT, maxRedirects: 0,
      connectTimeout: 10000, readTimeout: 20000, expectDataType: http.HttpDataType.ARRAY_BUFFER
    });
    if (result.responseCode !== 200 || !(result.result instanceof ArrayBuffer)) {
      throw new Error(INVALID);
    }
    return result.result;
  } catch {
    throw new Error('规则集下载失败，请检查网络和最终地址');
  } finally {
    request.destroy();
  }
}

export async function pickRuleFile(context: common.UIAbilityContext): Promise<string> {
  try {
    const result = await new picker.DocumentViewPicker(context).select({
      maxSelectNumber: 1, fileSuffixFilters: ['sing-box 规则集|.srs,.json', '所有文件|.*']
    });
    return result[0] ?? '';
  } catch {
    throw new Error('无法选择规则集');
  }
}

// Write a fresh immutable revision first. The settings transaction swaps
// references only after the actual Go parser and matcher have accepted it.
export async function importRules(context: common.Context, name: string, outbound: string,
  uri: string, url: string): Promise<RuleSet> {
  let data: ArrayBuffer;
  try {
    data = uri ? await readFile(uri) : await fetchRules(url);
  } catch (reason) {
    throw new Error(uri ? INVALID : (reason as Error).message);
  }
  if (data.byteLength < 4 || data.byteLength > LIMIT) {
    throw new Error(INVALID);
  }
  const bytes = new Uint8Array(data, 0, 3);
  const binary = bytes[0] === 83 && bytes[1] === 82 && bytes[2] === 83;
  try {
    const task: Promise<number> = core.validateRules(data, binary);
    if (await task !== 1) {
      throw new Error(INVALID);
    }
  } catch {
    throw new Error(INVALID);
  }
  const file = 'custom-' + util.generateRandomUUID() + (binary ? '.srs' : '.json');
  await writeAtomic(await ruleFolder(context) + '/' + file, data);
  return { file: file, name: name, outbound: outbound, enabled: true, url: uri ? undefined : url, updatedAt: Date.now() };
}

export async function discardRules(context: common.Context, sets: RuleSet[]): Promise<void> {
  for (const set of sets) {
    if (/^custom-[a-zA-Z0-9_-]{1,89}\.(json|srs)$/.test(set.file)) {
      try {
        await fileIo.unlink(context.filesDir + '/rules/' + set.file);
      } catch {
        // The committed database is authoritative even if cleanup failed.
      }
    }
  }
}
