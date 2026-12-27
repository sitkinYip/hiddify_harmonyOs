import { common } from '@kit.AbilityKit';
import core from 'libhiddify.so';
import { loadIdentity } from '../settings/SettingsStore';

export interface ShareSpec {
  mode?: string;
  password?: string;
  recipient?: string;
  openingKind?: string;
  opening?: string;
  lang?: string;
  method?: string;
  carrier?: string;
  hwid?: string;
}

export interface SharedText {
  issue?: ReceiverIssue;
  kind: string;
  text?: string;
  unlockable?: boolean;
  lengths?: Record<string, number>;
}

interface ReceiverIssue {
  stage: number;
  code: number;
}

interface ShareResponse {
  code: number;
  share?: SharedText;
}

export const NEED_PASSWORD = '请使用服务商提供的解锁密码';
export const WRONG_PASSWORD = '解锁失败，请检查密码和应用密钥是否匹配';

export async function protectCommand(op: string, content: string, options?: ShareSpec): Promise<SharedText> {
  let reply: ShareResponse;
  try {
    const task: Promise<string> = core.command(JSON.stringify({
      op: op, content: content, settings: options ? JSON.stringify(options) : ''
    }));
    reply = JSON.parse(await task) as ShareResponse;
  } catch {
    throw new Error('无法处理受保护的配置');
  }
  if (reply.code !== 0 || !reply.share) {
    throw new Error('无法处理受保护的配置');
  }
  const item = reply.share;
  switch (item.kind) {
    case 'key':
      if (op === 'profileKey' && item.issue && Number.isInteger(item.issue.stage) && Number.isInteger(item.issue.code)) {
        throw new Error(item.issue.stage + '/' + item.issue.code);
      }
      throw new Error('无法使用配置公钥，请确认接收方的公钥或重试');
    case 'large': throw new Error('配置超过 8 MB');
    case 'foreign': throw new Error('当前应用无法打开此配置，请让服务商使用本机公钥重新签发');
    case 'invalid': throw new Error('无法处理此格式，请检查配置和编码方式');
    case 'wrong': throw new Error(WRONG_PASSWORD);
    case 'password': throw new Error(NEED_PASSWORD);
    case 'plain': return item;
    case 'full':
    case 'fields':
    case 'link':
    case 'encoded':
    case 'decoded':
    case 'public':
      if (item.text) {
        return item;
      }
  }
  throw new Error('无法处理受保护的配置');
}

// Plain URLs, node lists and OpenVPN certificates must never be treated as
// locked Encodify text. Try an opted-in device ID locally, never in headers.
export async function receiveShare(context: common.Context, input: string, password: string = ''): Promise<SharedText> {
  const value = input.trim();
  const sealed = /^\s*(?:henc:\/\/|hiddify-enc:)/im.test(value) ||
    (value.startsWith('{') && /"_enc"\s*:/.test(value));
  if (!value || (!sealed && (/^(?:\[|\{|proxies\s*:)/i.test(value) ||
    (value.includes('://') && !/^(?:gz|zstd):\/\//i.test(value)) || value.includes('-----BEGIN ')))) {
    return { kind: 'plain' };
  }
  try {
    return await protectCommand('profileDecode', value, { password: password });
  } catch (reason) {
    const message = (reason as Error).message;
    if (message !== NEED_PASSWORD && message !== WRONG_PASSWORD) {
      throw new Error(message);
    }
    const identity = await loadIdentity(context);
    if (!identity.enabled || !identity.seed) {
      throw new Error(message);
    }
    return protectCommand('profileDecode', value, { password: password, hwid: identity.seed });
  }
}

export function validRecipient(value: string): boolean {
  return value === 'official' || value === 'device' || /^[A-Za-z0-9_-]{43}=?$/.test(value);
}

export function miniCarrier(before: string, after: string): string {
  return !before.trim() && !after.trim() ? '' :
    [before.trim(), '{}', after.trim()].filter((part: string): boolean => !!part).join(' ');
}

// GSM 03.38 extension characters occupy two places. A Unicode message is
// counted in UTF-16 units, just like the v6.2.1 share panel.
export function smsParts(text: string): number {
  const basic = '@£$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞÆæßÉ !"#¤%&\'()*+,-./0123456789:;<=>?' +
    '¡ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà';
  const extended = '^{}\\[~]|€\f';
  let size = 0;
  for (let i = 0; i < text.length; i++) {
    if (basic.includes(text[i])) {
      size++;
    } else if (extended.includes(text[i])) {
      size += 2;
    } else {
      return text.length <= 70 ? 1 : Math.ceil(text.length / 67);
    }
  }
  return size <= 160 ? 1 : Math.ceil(size / 153);
}
