import { url } from '@kit.ArkTS';
import { AppSettings, chainProvider, validTarget } from '../settings/SettingsStore';

export interface ProfileHints {
  test?: string;
  ip?: string;
  size?: string;
  sleep?: string;
  chain?: string;
  quicOff?: boolean;
  enabled: string[];
}

// Only the authority is visible. Paths and queries can contain subscription tokens.
export function subscriptionOrigin(address: string): string {
  if (!/^https?:\/\/[^/?#@\s\\]+(?:[/?][^\s#\\]*)?$/i.test(address)) {
    return '';
  }
  try {
    const parsed = url.URL.parseURL(address);
    if (!parsed.hostname || parsed.username || parsed.password || (parsed.port && Number(parsed.port) > 65535)) {
      return '';
    }
    return parsed.protocol + '//' + parsed.hostname + (parsed.port ? ':' + parsed.port : '');
  } catch {
    return '';
  }
}

function range(value: string, low: number, high: number): boolean {
  if (!/^(0|[1-9]\d{0,3})(-(0|[1-9]\d{0,3}))?$/.test(value)) {
    return false;
  }
  const parts = value.split('-');
  const a = Number(parts[0]);
  const b = Number(parts[1] ?? parts[0]);
  return low <= a && a <= b && b <= high;
}

export function parseProfileHints(fields: Record<string, string>): ProfileHints | undefined {
  const hints: ProfileHints = { enabled: [] };
  const test = fields['connection-test-url']?.trim() ?? '';
  const ip = fields['ipinfo-url']?.trim() ?? '';
  if (validTarget(test.replace(/^http:\/\//i, 'https://'))) {
    hints.test = test;
  }
  if (validTarget(ip)) {
    hints.ip = ip;
  }
  const parts = (fields['fragment'] ?? '').split(',').map(v => v.trim());
  const start = parts[0].toLowerCase() === 'tlshello' ? 1 : 0;
  if (parts.length >= 3 && !!parts[2] && range(parts[start], 1, 1500) && range(parts[start + 1], 0, 500)) {
    hints.size = parts[start];
    hints.sleep = parts[start + 1];
    hints.enabled.push('fragment');
  }
  const mode = fields['extra-security']?.trim() ?? '';
  if (chainProvider(mode)) {
    hints.chain = mode === 'warp' ? 'warp_auto' : mode;
  }
  if (['false', '0', 'off'].includes((fields['block-quic'] ?? '').trim().toLowerCase())) {
    hints.quicOff = true;
    hints.enabled.push('quic');
  }
  return hints.test || hints.ip || hints.size || hints.chain || hints.quicOff ? hints : undefined;
}

export function acceptedHints(fresh?: ProfileHints, previous?: ProfileHints): ProfileHints | undefined {
  if (!fresh || !previous) {
    return fresh;
  }
  // Bind permission to the complete value. A subsequent refresh cannot silently
  // change a permitted test destination or start another chain provider.
  const enabled: string[] = [];
  if (fresh.size && (!previous.size || previous.enabled.includes('fragment'))) {
    enabled.push('fragment');
  }
  if (fresh.quicOff && (!previous.quicOff || previous.enabled.includes('quic'))) {
    enabled.push('quic');
  }
  if (fresh.test && fresh.test === previous.test && previous.enabled.includes('test')) {
    enabled.push('test');
  }
  if (fresh.ip && fresh.ip === previous.ip && previous.enabled.includes('ip')) {
    enabled.push('ip');
  }
  if (fresh.chain && fresh.chain === previous.chain && previous.enabled.includes('chain')) {
    enabled.push('chain');
  }
  fresh.enabled = enabled;
  return fresh;
}

// Apply only to a private session snapshot. Never alter persisted global options.
export interface ProfileRuntime extends AppSettings {
  ipInfoUrl?: string;
  profileTest?: boolean;
}

export function applyProfileHints(config: ProfileRuntime, hints?: ProfileHints): void {
  if (!hints) {
    return;
  }
  if (hints.test && hints.enabled.includes('test')) {
    config.testUrl = hints.test;
    config.profileTest = true;
  }
  if (hints.ip && hints.enabled.includes('ip')) {
    config.ipInfoUrl = hints.ip;
  }
  if (hints.size && hints.sleep && hints.enabled.includes('fragment') && !config.tlsFragment) {
    config.tlsFragment = true;
    config.tlsFragmentSize = hints.size;
    config.tlsFragmentSleep = hints.sleep;
    config.tlsFragmentPackets = 'tlshello';
  }
  if (hints.quicOff && hints.enabled.includes('quic')) {
    config.blockQuic = false;
  }
  if (hints.chain && hints.enabled.includes('chain') && (!config.chainStatus || config.chainStatus === 'off') &&
    chainProvider(hints.chain)) {
    config.chainMode = hints.chain;
    config.chainGroup = undefined;
    config.chainStatus = 'extra_security';
    config.chainConsent = chainProvider(hints.chain);
    config.chainProfileId = '';
    config.chainNode = '';
    config.psiphonRegion = '';
  }
}
