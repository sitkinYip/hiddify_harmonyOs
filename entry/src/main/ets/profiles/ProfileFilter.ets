import { checkSize } from './Subscription';

export interface ProfileFilter {
  keepNames: string[];
  dropNames: string[];
  keepProtocols: string[];
  dropProtocols: string[];
  keepCountries: string[];
  dropCountries: string[];
  dropInsecure: boolean;
  dropDuplicates: boolean;
}

export interface FilterOptions {
  protocols: string[];
  countries: string[];
}

export function emptyFilter(): ProfileFilter {
  return {
    keepNames: [], dropNames: [], keepProtocols: [], dropProtocols: [], keepCountries: [],
    dropCountries: [], dropInsecure: false, dropDuplicates: false
  };
}

export function hasFilter(filter?: ProfileFilter): boolean {
  return !!filter && !!(filter.keepNames.length || filter.dropNames.length ||
    filter.keepProtocols.length || filter.dropProtocols.length || filter.keepCountries.length ||
    filter.dropCountries.length || filter.dropInsecure || filter.dropDuplicates);
}

function distinct(values: string[], count: number, pattern: RegExp): string[] {
  const clean = new Set<string>();
  for (const raw of values) {
    const value = raw.trim();
    if (value) {
      if (!pattern.test(value)) {
        throw new Error('请检查筛选内容，每个名称条件最多 128 字');
      }
      clean.add(value);
    }
  }
  if (clean.size > count) {
    throw new Error('筛选项太多，每组名称最多 32 条');
  }
  return Array.from(clean);
}

export function normalizedFilter(input?: ProfileFilter): ProfileFilter | undefined {
  if (!input) {
    return undefined;
  }
  const names = /^[^\x00-\x1f\x7f]{1,128}$/;
  const protocols = /^[a-z0-9_-]{1,32}$/;
  const countries = /^[A-Z]{2}$/;
  const output: ProfileFilter = {
    keepNames: distinct(input.keepNames, 32, names),
    dropNames: distinct(input.dropNames, 32, names),
    keepProtocols: distinct(input.keepProtocols, 32, protocols),
    dropProtocols: distinct(input.dropProtocols, 32, protocols),
    keepCountries: distinct(input.keepCountries, 676, countries),
    dropCountries: distinct(input.dropCountries, 676, countries),
    dropInsecure: input.dropInsecure === true,
    dropDuplicates: input.dropDuplicates === true
  };
  return hasFilter(output) ? output : undefined;
}

// The upstream filter uses the first flag in a tag, not a location guessed
// from a city name. Keep the picker in sync with what the core can match.
export function filterChoices(nodes: string[], types: string[]): FilterOptions {
  const countries = new Set<string>();
  for (const name of nodes) {
    const flag = name.match(/\ud83c[\udde6-\uddff]\ud83c[\udde6-\uddff]/);
    if (flag) {
      const offset = 0xdde6 - 65;
      countries.add(String.fromCharCode(flag[0].charCodeAt(1) - offset, flag[0].charCodeAt(3) - offset));
    }
  }
  return { protocols: Array.from(new Set<string>(types)).sort(), countries: Array.from(countries).sort() };
}

// This framing belongs exclusively to the private bridge. No filter header
// belongs in the source body, stored file, share payload or external input.
const FILTER_HEADER = '#!hdy-local-profile-filter-v1 ';

export function nativeBody(body: string, filter?: ProfileFilter): string {
  if (body.trimStart().startsWith(FILTER_HEADER) || body.trimStart().startsWith('#!hdy-local-vpn-v1 ')) {
    throw new Error('配置包含保留的筛选标记');
  }
  if (!hasFilter(filter)) {
    return body;
  }
  const value = FILTER_HEADER + JSON.stringify(filter) + '\n' + body;
  checkSize(value);
  return value;
}
