import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { subscriptionHwid } from './ProfileIdentity';
import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { MAX_INTERVAL_HOURS } from './ProfileSchedule';
import { keepHeader } from './KeepTop';

const MAX_BYTES = 8 * 1024 * 1024;
const CLIENT = 'HiddifyNext/6.2.1 (HarmonyOS) like ClashMeta v2ray sing-box';

export interface Usage {
  upload: number;
  download: number;
  total: number;
  expire: number;
}

export interface Subscription {
  source: string;
  title: string;
  content: string;
  usage: Usage;
  serverHours?: number;
  keepHeader?: number;
}

export function readUsage(value: string): Usage {
  const usage: Usage = { upload: 0, download: 0, total: 0, expire: 0 };
  for (const piece of value.split(';')) {
    const parts = piece.trim().split('=');
    if (parts.length !== 2) {
      continue;
    }
    const n = Number(parts[1]);
    if (!Number.isSafeInteger(n) || n < 0) {
      continue;
    }
    switch (parts[0].trim().toLowerCase()) {
      case 'upload': usage.upload = n; break;
      case 'download': usage.download = n; break;
      case 'total': usage.total = n; break;
      case 'expire': usage.expire = n >= 1000000000 && n <= 92233720368 ? n : 0; break;
    }
  }
  return usage;
}

function header(headers: Object, name: string): string {
  const fields = headers as Record<string, string>;
  for (const key of Object.keys(fields)) {
    if (key.toLowerCase() === name) {
      return String(fields[key]).trim();
    }
  }
  return '';
}

function profileTitle(raw: string): string {
  try {
    const decoded = /^base64:/i.test(raw) ?
      util.TextDecoder.create('utf-8').decodeToString(new util.Base64Helper().decodeSync(raw.substring(7))) :
      decodeURIComponent(raw);
    if (decoded.includes('://')) {
      return '';
    }
    return decoded.replace(/[\x00-\x1f\x7f]/g, ' ').trim().slice(0, 100);
  } catch {
    return '';
  }
}

export function unwrapImport(input: string): string {
  let text = input.trim().replace(/^hiddify:\/\/(?:import|install-config)\//i, '');
  if (/^https?%3A%2F%2F/i.test(text)) {
    try {
      text = decodeURIComponent(text);
    } catch {
      throw new Error('订阅链接格式不正确');
    }
  }
  return text;
}

export function checkSize(text: string): void {
  // A UTF-16 code unit occupies at most three UTF-8 bytes. Skip the extra
  // allocation for ordinary small inputs and reject oversized ASCII early.
  if (text.length > MAX_BYTES || (text.length * 3 > MAX_BYTES &&
    util.TextEncoder.create('utf-8').encodeInto(text).byteLength > MAX_BYTES)) {
    throw new Error('配置超过 8 MB');
  }
}

export function profileSource(input: string): string {
  const text = unwrapImport(input);
  if (!/^https?:\/\/[^\s]+$/i.test(text)) {
    return '';
  }
  const hash = text.indexOf('#');
  const source = hash < 0 ? text : text.substring(0, hash);
  const host = source.match(/^https?:\/\/([^/?#]+)/i);
  if (!host || /[@\\%]/.test(host[1]) || /[\x00-\x1f\x7f]/.test(source) || source.length > 16384) {
    throw new Error('请检查订阅链接');
  }
  return source;
}

// Some panels embed response headers as comments in the first ten lines of
// the subscription (sometimes itself Base64). Bound work on the UI thread.
function headerText(content: string): string {
  const sample = content.slice(0, 32768);
  if (!/^[A-Za-z0-9+/_=\r\n-]+$/.test(sample)) {
    return sample;
  }
  try {
    const encoded = sample.replace(/[\r\n]/g, '').replace(/-/g, '+').replace(/_/g, '/');
    const bytes = new util.Base64Helper().decodeSync(encoded + '='.repeat((4 - encoded.length % 4) % 4));
    return util.TextDecoder.create('utf-8').decodeToString(bytes);
  } catch {
    return sample;
  }
}

function embeddedHeaders(content: string): Record<string, string> {
  const values: Record<string, string> = {};
  for (const line of headerText(content).split('\n', 10)) {
    const match = line.match(/^(?:#|\/\/)\s*(profile-title|profile-update-interval|subscription-userinfo|keep-top)\s*:(.*)$/i);
    if (match) {
      values[match[1].toLowerCase()] = match[2].trim();
    }
  }
  return values;
}

function dispositionTitle(value: string): string {
  const encoded = value.match(/filename\*\s*=\s*(?:[^';]*'[^';]*')?([^;]+)/i);
  const plain = value.match(/filename\s*=\s*"([^"]*)"/i);
  return profileTitle(encoded?.[1] ?? '') || profileTitle(plain?.[1] ?? '');
}

function hasProtection(text: string): boolean {
  return /^[ \t]*(?:henc:\/\/|hiddify-enc:)/im.test(text) ||
    (text.trimStart().startsWith('{') && /"_enc"\s*:/.test(text));
}

export function protectedContent(content: string): boolean {
  return hasProtection(content) || hasProtection(headerText(content));
}

function serverInterval(value: string): number {
  if (!/^[0-9]+$/.test(value)) {
    return 0;
  }
  const hours = Number(value);
  return Number.isSafeInteger(hours) ? Math.min(hours, MAX_INTERVAL_HOURS) : 0;
}

// Only retry failures likely to pass. Never pass the platform's raw error to
// a caller, as it may contain the subscription URL or authentication details.
async function download(source: string, options: http.HttpRequestOptions): Promise<http.HttpResponse> {
  for (let attempt = 0; attempt < 2; ++attempt) {
    if (attempt > 0) {
      await new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 1000); });
    }
    const request = http.createHttp();
    let response: http.HttpResponse;
    try {
      response = await request.request(source, options);
    } catch (err) {
      const code = (err as BusinessError)?.code;
      if (code === 2300063) {
        throw new Error('配置超过 8 MB');
      }
      if (code === 2300058 || code === 2300060 || code === 2300077) {
        throw new Error('订阅服务器证书校验失败');
      }
      if (code === 2300047) {
        throw new Error('请使用订阅的最终地址');
      }
      if (code === 2300094) {
        throw new Error('订阅需要用户名和密码');
      }
      continue;
    } finally {
      request.destroy();
    }
    const status = response.responseCode;
    if (status >= 200 && status < 300) {
      return response;
    }
    if (status === 401 && /\bbasic\b/i.test(header(response.header, 'www-authenticate'))) {
      throw new Error('订阅需要用户名和密码');
    }
    if (attempt === 0 && (status === 429 || (status >= 500 && status <= 599))) {
      continue;
    }
    throw new Error('订阅服务器返回 HTTP ' + status);
  }
  throw new Error('无法下载订阅，请检查链接和网络');
}

export async function readSubscription(input: string, userAgent: string = '',
  authorization: string = '', context?: common.Context): Promise<Subscription> {
  const text = unwrapImport(input);
  if (!text || text.includes('\0')) {
    throw new Error('请填写订阅链接或节点配置');
  }
  checkSize(text);
  const source = profileSource(text);
  if (!source) {
    if (authorization) {
      throw new Error('本地配置不支持订阅认证');
    }
    const inline = embeddedHeaders(text);
    return { source: '', title: profileTitle(inline['profile-title'] ?? ''), content: text,
      usage: readUsage(inline['subscription-userinfo'] ?? ''), keepHeader: keepHeader(inline['keep-top']) };
  }
  const fragment = text.length > source.length ? profileTitle(text.substring(source.length + 1)) : '';
  const host = source.split('/')[2].split('?')[0];
  if (userAgent.length > 512 || /[^\x20-\x7e]/.test(userAgent)) {
    throw new Error('订阅 User-Agent 格式不正确');
  }
  const headers: Record<string, string> = { 'User-Agent': userAgent.trim() || CLIENT, 'Accept': '*/*' };
  if (authorization) {
    if (!/^https:\/\//i.test(source)) {
      throw new Error('用户名和密码仅适用于 HTTPS 订阅');
    }
    headers['Authorization'] = authorization;
  }
  const hwid = context && /^https:\/\//i.test(source) ? await subscriptionHwid(context, source) : '';
  if (hwid) {
    headers['x-hwid'] = hwid;
  }
  const options: http.HttpRequestOptions = {
    method: http.RequestMethod.GET,
    header: headers,
    usingCache: false,
    maxLimit: MAX_BYTES,
    connectTimeout: 10000,
    readTimeout: 20000,
    // Neither credentials nor a service-specific identifier may follow a redirect.
    maxRedirects: authorization || hwid ? 0 : 4,
    expectDataType: http.HttpDataType.STRING
  };
  const response = await download(source, options);
  if (typeof response.result !== 'string' || !response.result.trim() || response.result.includes('\0')) {
    throw new Error('订阅没有返回有效内容');
  }
  const content = response.result.trim();
  checkSize(content);
  if (/^<(?:!doctype|html)/i.test(content)) {
    throw new Error('链接返回的是网页，请使用订阅链接');
  }
  const inline = embeddedHeaders(content);
  const lookup = (name: string): string => header(response.header, name) || inline[name] || '';
  const title = profileTitle(lookup('profile-title')) || dispositionTitle(lookup('content-disposition')) ||
    fragment || host.slice(0, 100);
  const usage = readUsage(lookup('subscription-userinfo'));
  const serverHours = serverInterval(lookup('profile-update-interval'));
  return { source: source, title: title, content: content, usage: usage, serverHours: serverHours,
    keepHeader: keepHeader(lookup('keep-top')) };
}
