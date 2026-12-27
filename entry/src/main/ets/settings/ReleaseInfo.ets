export const PROJECT_URL: string = 'https://github.com/sitkinYip/hiddify_harmonyOs';
export const RELEASE_URL: string = PROJECT_URL + '/releases';
export const RELEASE_API: string = 'https://api.github.com/repos/sitkinYip/hiddify_harmonyOs/releases?per_page=30';
export const UPSTREAM_URL: string = 'https://github.com/hiddify/hiddify-app';
export const LICENSE_URL: string = UPSTREAM_URL + '/blob/v6.2.1/LICENSE.md';

interface SourceRelease {
  tag_name: string;
  draft: boolean;
  prerelease: boolean;
  body?: string;
}

interface VersionParts {
  release: number[];
  pre: string[];
}

export interface ReleaseInfo {
  tag: string;
  notes: string;
  beta: boolean;
}

function parts(version: string): VersionParts | undefined {
  const match = /^[vV]?(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})(?:-([0-9a-zA-Z.-]+))?(?:\+[0-9a-zA-Z.-]+)?$/.exec(version);
  if (!match || version.length > 96) {
    return undefined;
  }
  const pre = match[4] ? match[4].split('.') : [];
  if (pre.some((s: string): boolean => !s || /^0\d/.test(s))) {
    return undefined;
  }
  return { release: [Number(match[1]), Number(match[2]), Number(match[3])], pre: pre };
}

function compare(a: VersionParts, b: VersionParts): number {
  for (let i = 0; i < 3; i++) {
    if (a.release[i] !== b.release[i]) {
      return a.release[i] - b.release[i];
    }
  }
  if (!a.pre.length || !b.pre.length) {
    return b.pre.length - a.pre.length;
  }
  for (let i = 0; i < Math.min(a.pre.length, b.pre.length); i++) {
    const x = a.pre[i];
    const y = b.pre[i];
    if (x === y) {
      continue;
    }
    if (/^\d+$/.test(x) && /^\d+$/.test(y)) {
      return x.length === y.length ? (x < y ? -1 : 1) : x.length - y.length;
    }
    if (/^\d+$/.test(x) !== /^\d+$/.test(y)) {
      return /^\d+$/.test(x) ? -1 : 1;
    }
    return x < y ? -1 : 1;
  }
  return a.pre.length - b.pre.length;
}

// Treat every response, including mirrors, as data. Never use a URL or
// download an asset from the response. The app opens only RELEASE_URL.
export function newerRelease(text: string, current: string, includeBeta: boolean): ReleaseInfo | undefined {
  const entries = JSON.parse(text) as SourceRelease[];
  const installed = parts(current);
  if (!installed || !Array.isArray(entries)) {
    throw new Error('release');
  }
  let candidate = installed;
  let found: ReleaseInfo | undefined = undefined;
  let valid = entries.length === 0;
  for (const item of entries) {
    if (!item || typeof item.tag_name !== 'string' || item.draft !== false || typeof item.prerelease !== 'boolean') {
      continue;
    }
    const version = parts(item.tag_name);
    if (!version) {
      continue;
    }
    valid = true;
    const beta = item.prerelease || version.pre.length > 0;
    if ((!includeBeta && beta) || compare(version, candidate) <= 0) {
      continue;
    }
    const body = typeof item.body === 'string' ? item.body : '';
    found = { tag: item.tag_name, beta: beta,
      notes: body.replace(/[\u0000-\u0009\u000b-\u001f\u007f\u202a-\u202e\u2066-\u2069]/g, '').trim().slice(0, 3000) };
    candidate = version;
  }
  if (!valid) {
    throw new Error('release');
  }
  return found;
}

export function checkDue(now: number, last: number, enabled: boolean): boolean {
  return enabled && (!last || now < last || now - last >= 86400000);
}

export function suggestedRegion(region: string, locale: string, offset: number): string {
  const home = region.toLowerCase();
  if (['af', 'br', 'cn', 'id', 'ir', 'ru', 'tr'].includes(home)) {
    return home;
  }
  if (home) {
    return 'other';
  }
  const language = locale.toLowerCase();
  if (offset === 270 || language.startsWith('ps')) {
    return 'af';
  }
  if (offset === 210 || language.startsWith('fa')) {
    return 'ir';
  }
  if (language.startsWith('zh') && offset === 480) {
    return 'cn';
  }
  return 'other';
}

export function coreStamp(source: string): string {
  return /^v[0-9]+\.[0-9]+\.[0-9]+@[a-f0-9]{40}$/.test(source) ? source : '';
}

export function appStamp(source: string): string {
  return /^[a-f0-9]{40}(-dirty)?$/.test(source) ? source : '';
}

// Scrub common pasted credentials in the user's description. Automatic
// diagnostics below are strictly allowlisted, independent of this filter.
export function cleanDescription(source: string): string {
  return source.slice(0, 1200)
    .replace(/-----BEGIN [^-]*PRIVATE KEY-----[\s\S]*?(?:-----END [^-]*PRIVATE KEY-----|$)/gi, '[…]')
    .replace(/[a-z][\w+.-]*:\/\/[^\s]+/gi, '[…]')
    .replace(/(password|private[_ -]?key|secret|token|authorization|密码|密钥|令牌)\s*[:=：]\s*[^\n]*/gi, '[…]')
    .replace(/\b(?:\d{1,3}\.){3}\d{1,3}\b/g, '[…]')
    .replace(/\b[0-9a-f]{8}-[0-9a-f-]{27,}\b/gi, '[…]')
    .replace(/[\u0000-\u0009\u000b-\u001f\u007f\u202a-\u202e\u2066-\u2069]/g, '').trim();
}
