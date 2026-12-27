import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { subscriptionHwid } from './ProfileIdentity';
import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { MAX_INTERVAL_HOURS } from './ProfileSchedule';
import { keepHeader } from './KeepTop';
import core from 'libhiddify.so';
import { ProfileHints, parseProfileHints } from './ProfileOverrides';
import { ProfileAccess, ProfileAccessError } from './ProfileReport';

const MAX_BYTES = 8 * 1024 * 1024;
const CLIENT = 'HiddifyNext/6.2.1 (HarmonyOS) like ClashMeta v2ray sing-box';

// A single writer issues one download at a time. Cancelling races both the
// platform request and core fallback, then checks the same token before SQL.
export class SubscriptionJob {
  cancelled: boolean = false;
  private interrupt?: () => void;
  private attempts: number = 0;
  private report: (value: string, active: boolean) => void;

  constructor(report: (value: string, active: boolean) => void) {
    this.report = report;
  }

  cancel(): void {
    this.cancelled = true;
    this.interrupt?.();
    this.report('正在取消', false);
  }

  check(): void {
    if (this.cancelled) {
      throw new Error('已取消下载');
    }
  }

  start(): void {
    this.check();
    this.attempts = 0;
    this.report('正在下载', true);
  }

  retry(why: string): void {
    this.check();
    this.attempts++;
    this.report(why + '，第 ' + this.attempts + ' 次重试', true);
  }

  finish(): void {
    this.check();
    this.report('', false);
  }

  async wait<T>(task: Promise<T>, nativeId: string = ''): Promise<T> {
    const stopped = new Promise<T>((_resolve, reject): void => {
      this.interrupt = (): void => {
        reject(new Error('已取消下载'));
        if (nativeId) {
          stopFallback(nativeId);
        }
      };
    });
    try {
      const result = await Promise.race<T>([task, stopped]);
      this.check();
      return result;
    } finally {
      this.interrupt = undefined;
    }
  }
}

export interface Usage {
  upload: number;
  download: number;
  total: number;
  expire: number;
  unlimited?: boolean;
}

export interface Subscription {
  source: string;
  title: string;
  content: string;
  usage: Usage;
  serverHours?: number;
  keepHeader?: number;
  hints?: ProfileHints;
  downloadNotice?: string;
  proxyFailure?: string;
}

export function readUsage(value: string): Usage {
  const usage: Usage = { upload: 0, download: 0, total: 0, expire: 0 };
  let sent = false;
  let received = false;
  let zero = false;
  for (const piece of value.split(';')) {
    const parts = piece.trim().split('=');
    if (parts.length !== 2) {
      continue;
    }
    const text = parts[1].trim();
    if (!/^\+?(?:\d+(?:\.\d*)?|\.\d+)(?:e[+-]?\d+)?$/i.test(text)) {
      continue;
    }
    const n = Math.trunc(Number(text));
    if (!Number.isSafeInteger(n) || n < 0) {
      continue;
    }
    switch (parts[0].trim().toLowerCase()) {
      case 'upload': usage.upload = n; sent = true; break;
      case 'download': usage.download = n; received = true; break;
      case 'total': usage.total = n; zero = n === 0; break;
      case 'expire': usage.expire = n >= 1000000000 && n <= 92233720368 ? n : 0; break;
    }
  }
  // Legacy rows without a header have four zero counters. Preserve that
  // distinction without inventing a huge limit or changing the table.
  if (!usage.total && (zero || (sent && received))) {
    usage.unlimited = true;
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

// Url parsing normally erases :80 / :443. Preserve explicit default ports
// because ray2sing requires one even for a plain HTTP(S) proxy.
export function mayBeHttpProxy(input: string): boolean {
  const text = input.trim();
  if (text.length > 16384 || /[\s\\\x00-\x1f\x7f]/.test(text)) {
    return false;
  }
  const match = /^https?:\/\/(?:[^/?#@]+@)?(\[[\da-f:.]+\]|[^/?#@:%]+):(\d{1,5})\/?(?:\?([^#]*))?(?:#.*)?$/i.exec(text);
  if (!match || Number(match[2]) < 1 || Number(match[2]) > 65535) {
    return false;
  }
  try {
    for (const pair of (match[3] ?? '').split('&')) {
      if (pair) {
        const key = decodeURIComponent(pair.split('=')[0]).trim().toLowerCase().replace(/[_-]/g, '');
        if (!['tls', 'sni', 'insecure', 'allowinsecure', 'path'].includes(key)) {
          return false;
        }
      }
    }
  } catch {
    return false;
  }
  return true;
}

export function profileSource(input: string): string {
  const text = unwrapImport(input);
  if (!/^https?:\/\/[^\s]+$/i.test(text)) {
    return '';
  }
  const hash = text.indexOf('#');
  const source = hash < 0 ? text : text.substring(0, hash);
  const host = source.match(/^https?:\/\/([^/?#]+)/i);
  if (host && host[1].includes('@') && mayBeHttpProxy(text)) {
    // Never send the credentials of an inline proxy to a web server.
    return '';
  }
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
    const match = line.match(/^(?:#|\/\/)\s*(profile-title|profile-update-interval|subscription-userinfo|keep-top|connection-test-url|ipinfo-url|fragment|extra-security|block-quic)\s*:(.*)$/i);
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

interface NativeDownload {
  status: number;
  problem: number;
  via: string;
  body: string;
  header: Record<string, string>;
}

interface FetchReply {
  code: number;
  fetch?: NativeDownload;
}

interface Download {
  result: string;
  header: Object;
  downloadNotice?: string;
  problem?: string;
  proxyCandidate?: boolean;
}

async function stopFallback(id: string): Promise<void> {
  try {
    const cancellation: Promise<string> = core.command(JSON.stringify({ op: 'profileFetchCancel', id: id }));
    await cancellation;
  } catch {
    // The token still bars any late result from reaching the database.
  }
}

async function alternate(source: string, headers: Record<string, string>, job?: SubscriptionJob): Promise<NativeDownload | undefined> {
  job?.check();
  try {
    const content = JSON.stringify({ source: source, agent: headers['User-Agent'],
      auth: headers['Authorization'] ?? '', hwid: headers['x-hwid'] ?? '' });
    const id = job ? util.generateRandomUUID() : '';
    const task: Promise<string> = core.command(JSON.stringify({ op: 'profileFetch', id: id, content: content }));
    const answer = JSON.parse(job ? await job.wait(task, id) : await task) as FetchReply;
    return answer.code === 0 ? answer.fetch : undefined;
  } catch {
    job?.check();
    return undefined;
  }
}

// Pinned hcore FetchUrlError values. Never report raw system or server text.
function failure(problem: number): string {
  switch (problem) {
    case 1: return '无法下载订阅，连接超时';
    case 2: return '无法解析订阅服务器域名，请检查地址';
    case 3: return '订阅服务器拒绝连接';
    case 4: return '订阅连接已中断';
    case 5: return '网络不可用，请联网后重试';
    case 6: return '无法建立安全连接';
    case 7: return '订阅服务器证书校验失败';
    case 9: return '配置超过 8 MB';
    default: return '无法下载订阅，请检查链接和网络';
  }
}

function statusFailure(status: number): string {
  const message = '订阅服务器返回 HTTP ' + status;
  if (status === 404 || status === 410) {
    return message + '，请检查订阅地址';
  }
  if (status === 401 || status === 403) {
    return message + '，请检查订阅是否已过期';
  }
  if (status === 429 || status >= 500) {
    return message + '，请稍后重试';
  }
  return message;
}

function connectionFailure(code: number): Download {
  const header: Record<string, string> = {};
  return { result: '', header: header, problem: failure(code), proxyCandidate: [1, 3, 4, 6, 7, 8].includes(code) };
}

function requestsBasicLogin(headers: Object): boolean {
  // Multiple challenges can share one field. A quoted realm may itself
  // contain commas or the word "Basic" without requesting a password.
  const challenges = header(headers, 'www-authenticate').replace(/"(?:\\.|[^"\\])*"/g, '""');
  return /(?:^|,)\s*basic(?:\s|,|$)/i.test(challenges);
}

function httpFailure(status: number, headers: Object): Download {
  if (status === 401 && requestsBasicLogin(headers)) {
    throw new ProfileAccessError(ProfileAccess.Login);
  }
  // A login page or a provider's own refusal must not replace a subscription.
  const empty: Record<string, string> = {};
  return { result: '', header: empty, problem: statusFailure(status),
    proxyCandidate: status >= 400 && status < 500 && ![401, 403, 404, 410, 429].includes(status) };
}

async function download(source: string, options: http.HttpRequestOptions, headers: Record<string, string>,
  encrypted: boolean, job?: SubscriptionJob): Promise<Download> {
  job?.start();
  if (encrypted) {
    // The URL is opened only inside the Go fetcher. Never fall back to
    // NetworkKit or redirects when the provider has hidden the destination.
    const response = await alternate(source, headers, job);
    if (!response || response.problem) {
      return connectionFailure(response?.problem ?? 8);
    }
    if (response.status < 200 || response.status >= 300) {
      return httpFailure(response.status, response.header);
    }
    return { result: response.body, header: response.header };
  }
  let transport = 0;
  let httpStatus = 0;
  for (let attempt = 0; attempt < 2; ++attempt) {
    if (attempt > 0) {
      job?.retry(transport ? failure(transport) : 'HTTP ' + httpStatus);
      const delay = new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 1000); });
      await (job ? job.wait(delay) : delay);
      job?.check();
      if (transport) {
        const retry = await alternate(source, headers, job);
        if (retry) {
          if (retry.problem !== 0) {
            return connectionFailure(retry.problem);
          }
          if (retry.status < 200 || retry.status >= 300) {
            return httpFailure(retry.status, retry.header);
          }
          return { result: retry.body, header: retry.header,
            downloadNotice: retry.via === 'fragment' ? '已用分片连接下载' : '已用备用连接下载' };
        }
      }
    }
    let request: http.HttpRequest | undefined = undefined;
    let response: http.HttpResponse;
    try {
      request = http.createHttp();
      const task = request.request(source, options);
      response = job ? await job.wait(task) : await task;
    } catch (err) {
      job?.check();
      const code = (err as BusinessError)?.code;
      if (!request) {
        throw new Error('无法发起下载，请稍后重试');
      }
      if (code === 2300001 || code === 2300003) {
        throw new Error('请检查订阅链接');
      }
      if (code === 2300063) {
        throw new Error('配置超过 8 MB');
      }
      if (code === 2300058 || code === 2300060 || code === 2300077) {
        return connectionFailure(7);
      }
      if (code === 2300047) {
        throw new Error('请使用订阅的最终地址');
      }
      if (code === 2300094) {
        throw new ProfileAccessError(ProfileAccess.Login);
      }
      switch (code) {
        case 2300005:
        case 2300006: transport = 2; break;
        case 2300007: transport = 3; break;
        case 2300028: transport = 1; break;
        case 2300056: transport = 4; break;
        default: transport = 8;
      }
      continue;
    } finally {
      request?.destroy();
    }
    const status = response.responseCode;
    if (status >= 200 && status < 300) {
      return { result: response.result as string, header: response.header,
        downloadNotice: attempt > 0 ? '重试成功' : undefined };
    }
    if (attempt === 0 && (status === 429 || (status >= 500 && status <= 599))) {
      httpStatus = status;
      continue;
    }
    return httpFailure(status, response.header);
  }
  return connectionFailure(transport);
}

export async function readSubscription(input: string, userAgent: string = '',
  authorization: string = '', context?: common.Context, allowProxy: boolean = false,
  encrypted: boolean = false, job?: SubscriptionJob): Promise<Subscription> {
  job?.check();
  const text = unwrapImport(input);
  if (!text || text.includes('\0')) {
    throw new Error('请填写订阅链接或节点配置');
  }
  checkSize(text);
  const source = encrypted ? text : profileSource(text);
  if (!source) {
    if (authorization) {
      throw new Error('本地配置不支持订阅认证');
    }
    const inline = embeddedHeaders(text);
    return { source: '', title: profileTitle(inline['profile-title'] ?? ''), content: text,
      usage: readUsage(inline['subscription-userinfo'] ?? ''), keepHeader: keepHeader(inline['keep-top']),
      hints: parseProfileHints(inline), downloadNotice: mayBeHttpProxy(text) ? '已识别为 HTTP 代理' : undefined };
  }
  const fragment = text.length > source.length ? profileTitle(text.substring(source.length + 1)) : '';
  const host = encrypted ? '加密订阅' : source.split('/')[2].split('?')[0];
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
  const possible = allowProxy && !authorization && mayBeHttpProxy(text);
  const response = await download(source, options, headers, encrypted, job);
  job?.check();
  if (possible && (response.proxyCandidate || (!response.problem && typeof response.result === 'string' &&
    !response.result.trim()))) {
    return { source: '', title: fragment, content: text, usage: readUsage(''),
      proxyFailure: response.problem || '订阅没有返回有效内容', downloadNotice: '已识别为 HTTP 代理' };
  }
  if (response.problem) {
    throw new Error(response.problem);
  }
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
  const fields: Record<string, string> = {};
  for (const key of ['connection-test-url', 'ipinfo-url', 'fragment', 'extra-security', 'block-quic']) {
    const value = lookup(key);
    if (value) {
      fields[key] = value;
    }
  }
  return { source: source, title: title, content: content, usage: usage, serverHours: serverHours,
    hints: parseProfileHints(fields), downloadNotice: response.downloadNotice,
    keepHeader: keepHeader(lookup('keep-top')) };
}
