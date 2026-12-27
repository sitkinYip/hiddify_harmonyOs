interface CatalogText {
  zh?: string;
  en?: string;
}

interface CatalogTags {
  zh?: string[];
  en?: string[];
}

interface CatalogItem {
  region: string[];
  title: CatalogText;
  tags?: CatalogTags;
  consent?: CatalogText;
  sublink: string;
  needed_features?: string[];
}

interface Catalog {
  profiles: CatalogItem[];
}

export interface FreeEntry {
  title: string;
  description: string;
  origin: string;
  consent: string;
  sublink: string;
  features: string[];
}

function line(value: string = '', max: number = 100): string {
  return typeof value === 'string' ?
    value.replace(/[\u0000-\u001f\u007f\u202a-\u202e\u2066-\u2069]/g, ' ').trim().slice(0, max) : '';
}

function local(value?: CatalogText, max: number = 100): string {
  return line(value?.zh, max) || line(value?.en, max);
}

export function catalogProvider(features: string[]): string {
  return features.includes('psiphon_over_proxies') ? 'psiphon' :
    (features.includes('warp_over_proxies') ? 'warp' : '');
}

// A remote catalog can request a provider, never grant it. Only this local
// transition after the provider's own confirmation produces a provider ID.
// The parser rejects provider IDs in needed_features.
export function reviewedEntry(item: FreeEntry, consent: string): FreeEntry | undefined {
  const provider = catalogProvider(item.features);
  if (consent !== provider) {
    return undefined;
  }
  const enabled = item.features.includes('fragment') ? ['fragment'] : [];
  if (provider) {
    enabled.push(provider);
  }
  return { title: item.title, description: item.description, origin: item.origin,
    consent: item.consent, sublink: item.sublink, features: enabled };
}

export function catalogOptions(features: string[]): string {
  const options: string[] = [];
  if (features.includes('psiphon_over_proxies')) {
    options.push('Psiphon 链式代理');
  } else if (features.includes('warp_over_proxies')) {
    options.push('WARP 链式代理');
  }
  if (features.includes('fragment')) {
    options.push('TLS 分片');
  }
  return options.join('、');
}

export function freeProfiles(raw: string, region: string): FreeEntry[] {
  const result: FreeEntry[] = [];
  const data = JSON.parse(raw) as Catalog;
  if (!Array.isArray(data?.profiles)) {
    throw new Error('目录格式无效');
  }
  for (const item of data.profiles) {
    const title = local(item?.title);
    if (!title || !Array.isArray(item?.region) ||
      (item.region.length && !item.region.some((r: string): boolean => typeof r === 'string' && r.toLowerCase() === region))) {
      continue;
    }
    const features = item.needed_features ?? [];
    if (!Array.isArray(features) || features.some((f: string): boolean =>
      !['psiphon_over_proxies', 'warp_over_proxies', 'fragment'].includes(f))) {
      continue;
    }
    if (typeof item.sublink !== 'string' || item.sublink.length > 4096 ||
      !/^https:\/\/[a-z0-9.-]+\.[a-z]{2,63}\/[^\s\\#]+$/i.test(item.sublink)) {
      continue;
    }
    const host = item.sublink.split('/')[2].toLowerCase();
    if (/\.(?:local|localhost|internal|invalid|arpa|lan|home|onion)$/.test(host) ||
      host.split('.').some((part: string): boolean => !/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(part))) {
      continue;
    }
    const tags = item.tags?.zh ?? item.tags?.en;
    const description = Array.isArray(tags) ? tags.slice(0, 4).map((text: string): string => line(text, 24))
      .filter((text: string): boolean => !!text).join(' · ') : '';
    result.push({ title: title, description: description, origin: host, consent: local(item.consent, 1200),
      sublink: item.sublink, features: features });
    if (result.length === 100) {
      break;
    }
  }
  return result;
}
