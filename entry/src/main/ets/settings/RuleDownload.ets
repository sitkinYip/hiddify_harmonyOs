import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { http } from '@kit.NetworkKit';
import core from 'libhiddify.so';
import { libraryFiles } from './SettingsStore';

export interface RuleBytes {
  name: string;
  data: ArrayBuffer;
}

export interface RuleDownload {
  revision: string;
  files: RuleBytes[];
}

interface GitObject {
  type: string;
  sha: string;
}

interface GitRef {
  ref: string;
  object: GitObject;
}

// Both publishing branches are refs/heads/rule-set. See docs/advanced-routing.md
// for the bundled revisions and the upstream license texts in docs/.
const HIDDIFY = 'hiddify/hiddify-geo'; // GPL-3.0
const SAGER = 'SagerNet/sing-geosite'; // GPL-3.0-or-later, domain-list-community data under MIT
const REF = 'heads/rule-set';
const META_LIMIT = 16 * 1024;
const FILE_LIMIT = 12 * 1024 * 1024;
const BAD_VERSION = '无法识别规则库版本';
const BAD_RULES = '规则库文件无效或与当前版本不兼容';
const TOO_LARGE = '规则库文件超过 12 MiB';
const REDIRECT = '规则库地址发生重定向，已停止下载';

function failure(code?: number): string {
  switch (code) {
    case 2300028: return '规则库请求超时，请稍后重试';
    case 2300047: return REDIRECT;
    case 2300058:
    case 2300060:
    case 2300077: return '规则库服务器证书校验失败';
    default: return '无法连接规则库，请检查网络';
  }
}

async function fetchBytes(url: string, metadata: boolean): Promise<ArrayBuffer> {
  const limit = metadata ? META_LIMIT : FILE_LIMIT;
  const headers: Record<string, string> = {
    'User-Agent': 'Hiddify-HarmonyOS-rules',
    'Accept': metadata ? 'application/vnd.github+json' : 'application/octet-stream',
    'Cache-Control': 'no-cache'
  };
  let request: http.HttpRequest | undefined;
  let response: http.HttpResponse;
  try {
    request = http.createHttp();
    response = await request.request(url, {
      method: http.RequestMethod.GET, header: headers, expectDataType: http.HttpDataType.ARRAY_BUFFER,
      usingCache: false, maxLimit: limit, maxRedirects: 0, connectTimeout: 10000, readTimeout: 20000
    });
  } catch (error) {
    const code = (error as BusinessError)?.code;
    throw new Error(code === 2300063 ? (metadata ? BAD_VERSION : TOO_LARGE) : failure(code));
  } finally {
    try {
      request?.destroy();
    } catch {
      // A closed HTTP handle must not replace the sanitized request outcome.
    }
  }
  const status: number = response.responseCode;
  if (status === 403 || status === 429) {
    throw new Error('规则库访问受限，请稍后重试');
  }
  if (status >= 300 && status < 400) {
    throw new Error(REDIRECT);
  }
  if (status !== 200) {
    throw new Error(metadata ? '无法获取规则库版本' : '规则库下载失败，请稍后重试');
  }
  const data = response.result;
  if (!(data instanceof ArrayBuffer) || data.byteLength === 0) {
    throw new Error(metadata ? BAD_VERSION : BAD_RULES);
  }
  if (data.byteLength > limit) {
    throw new Error(metadata ? BAD_VERSION : TOO_LARGE);
  }
  return data;
}

async function head(repo: string): Promise<string> {
  const bytes = await fetchBytes('https://api.github.com/repos/' + repo + '/git/ref/' + REF, true);
  try {
    const text = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(bytes));
    const record = JSON.parse(text) as GitRef;
    if (record?.ref === 'refs/' + REF && record.object?.type === 'commit' &&
      typeof record.object.sha === 'string' && /^[0-9a-f]{40}$/.test(record.object.sha) &&
      record.object.sha !== '0'.repeat(40)) {
      return record.object.sha;
    }
  } catch {
    // Never include an upstream response or parser message in a UI error.
  }
  throw new Error(BAD_VERSION);
}

async function rule(base: string, path: string, name: string): Promise<RuleBytes> {
  const bytes = await fetchBytes(base + path, false);
  const header = new Uint8Array(bytes, 0, Math.min(bytes.byteLength, 4));
  if (bytes.byteLength <= 4 || header[0] !== 83 || header[1] !== 82 || header[2] !== 83 || !header[3]) {
    throw new Error(BAD_RULES);
  }
  try {
    const task: Promise<number> = core.validateRules(bytes, true);
    if (await task === 1) {
      return { name: name, data: bytes };
    }
  } catch {
    // A rejected bridge call is not a usable revision.
  }
  throw new Error(BAD_RULES);
}

// Resolve each needed head once per group. Never use a moving ref or a URL
// supplied by a server or by the saved settings to retrieve the binaries.
export async function downloadRules(group: string, previous: string): Promise<RuleDownload> {
  const members = libraryFiles(group);
  if (members.length === 0) {
    throw new Error('不支持此规则库');
  }
  const primary = group !== 'system' ? await head(HIDDIFY) : '';
  const extra = ['cn', 'ads', 'system'].includes(group) ? await head(SAGER) : '';
  const revision = [primary, extra].filter((sha: string): boolean => !!sha).join('+');
  const files: RuleBytes[] = [];
  if (previous === revision) {
    return { revision: revision, files: files };
  }
  const base = 'https://raw.githubusercontent.com/' + HIDDIFY + '/' + primary + '/';
  const supplemental = 'https://raw.githubusercontent.com/' + SAGER + '/' + extra + '/';
  if (group === 'cn') {
    files.push(await rule(base, 'country/geosite-cn.srs', 'geosite-cn.srs'));
    files.push(await rule(base, 'country/geoip-cn.srs', 'geoip-cn.srs'));
    files.push(await rule(supplemental, 'geosite-cn.srs', 'geosite-cn-extra.srs'));
  } else if (group === 'ads') {
    files.push(await rule(base, 'block/geosite-category-ads-all.srs', 'geosite-ads.srs'));
    files.push(await rule(supplemental, 'geosite-category-ads-all.srs', 'geosite-ads-extra.srs'));
    for (const name of members.slice(2)) {
      files.push(await rule(base, 'block/' + name, name));
    }
  } else if (group === 'system') {
    files.push(await rule(supplemental, 'geosite-huawei.srs', 'geosite-huawei.srs'));
  } else {
    for (const name of members) {
      files.push(await rule(base, 'country/' + name, name));
    }
  }
  return { revision: revision, files: files };
}
