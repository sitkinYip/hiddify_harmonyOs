import { common } from '@kit.AbilityKit';
import { url } from '@kit.ArkTS';
import core from 'libhiddify.so';
import { loadIdentity } from '../settings/SettingsStore';

// Hiddify 6.2.1, profile/data/subscription_identity.dart. Generate only after
// an explicit opt-in. No device serial, advertising ID or account is read.
export async function makeSubscriptionSeed(): Promise<string> {
  try {
    const task: Promise<string> = core.seed();
    const seed = await task;
    if (/^[A-Za-z0-9]{24}$/.test(seed)) {
      return seed;
    }
  } catch {
    // No weak fallback when the native secure generator is unavailable.
  }
  throw new Error('暂时无法生成设备标识');
}

async function forHost(base: string, host: string): Promise<string> {
  try {
    const task: Promise<string> = core.hostID(base, host.toLowerCase());
    const value = await task;
    if (/^[a-f0-9]{32}$/.test(value)) {
      return value;
    }
  } catch {
    // Do not surface platform errors or the raw installation key.
  }
  throw new Error('无法生成此域名的设备标识');
}

export async function subscriptionHwid(context: common.Context, source: string): Promise<string> {
  if (!/^https:\/\//i.test(source)) {
    return '';
  }
  const identity = await loadIdentity(context);
  if (!identity.enabled) {
    return '';
  }
  let host = '';
  try {
    const target = url.URL.parseURL(source);
    if (target.protocol === 'https:' && !target.username && !target.password) {
      host = target.hostname.replace(/^\[([0-9a-f:.]+)\]$/i, '$1');
    }
  } catch {
    // URL parse errors may contain the entire subscription.
  }
  if (!host) {
    throw new Error('请检查订阅地址的域名');
  }
  return identity.perHost ? await forHost(identity.seed, host) : identity.seed;
}
