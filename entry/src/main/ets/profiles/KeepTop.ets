// The stored override is per subscription. A missing count follows the
// provider header, then the Android v6.2.1 default of five.
export interface KeepTop {
  count: number;
  quick: boolean;
  firstFound: boolean;
  countries: string[];
  protocols: string[];
  transports: string[];
  security: string[];
  maxPing: number;
  tags: string[];
  pinned: string[];
  follow?: boolean;
}

export interface KeepRuntime extends KeepTop {
  regions?: string[];
  observed?: string[];
  delays?: number[];
}

export interface KeepKinds {
  types: string[];
  transports: string[];
  security: string[];
}

export interface KeepChoice {
  key: string;
  count: number;
}

export const ANSWERING: number = -2;
export const KEEP_ALL: number = -1;
export const DEFAULT_KEEP: number = 5;

export function keepHeader(value: string = ''): number | undefined {
  const text = value.trim();
  const n = Number(text);
  return /^[-+]?\d+$/.test(text) && Number.isSafeInteger(n) && (n === KEEP_ALL || n > 0) ? n : undefined;
}

function keys(values: string[] | undefined, upper: boolean = false): string[] {
  const clean = new Set<string>();
  if (Array.isArray(values)) {
    for (const item of values) {
      if (typeof item === 'string' && (upper ? /^[A-Za-z]{2}$/ : /^[\w-]{1,32}$/).test(item)) {
        clean.add(upper ? item.toUpperCase() : item.toLowerCase());
      }
    }
  }
  return Array.from(clean);
}

function tags(input?: string[]): string[] {
  if (!Array.isArray(input)) {
    return [];
  }
  return Array.from(new Set<string>(input.filter((s: string) => typeof s === 'string' && !!s))).slice(0, 4096);
}

export function keepSettings(input?: KeepTop, header?: number): KeepRuntime {
  const chosen = input?.count ?? 0;
  const valid = chosen === ANSWERING || chosen === KEEP_ALL || (Number.isSafeInteger(chosen) && chosen > 0);
  const follow = !valid || input?.follow === true;
  const ping = input?.maxPing ?? 0;
  return {
    count: follow ? (header ?? DEFAULT_KEEP) : chosen,
    quick: input?.quick !== false, firstFound: input?.firstFound === true,
    countries: keys(input?.countries, true), protocols: keys(input?.protocols),
    transports: keys(input?.transports), security: keys(input?.security),
    maxPing: Number.isInteger(ping) && ping > 0 && ping <= 60000 ? ping : 0,
    tags: tags(input?.tags), pinned: tags(input?.pinned), follow: follow
  };
}

export function keepOverride(value: KeepTop, header?: number): KeepTop | undefined {
  const next = keepSettings(value, header);
  return JSON.stringify(next) === JSON.stringify(keepSettings(undefined, header)) ? undefined : next;
}

export function keepLabel(value: KeepTop): string {
  if (value.tags.length) {
    return '手选 ' + value.tags.length + ' 个';
  }
  if (value.count === ANSWERING) {
    return '有响应的节点';
  }
  return value.count === KEEP_ALL ? '全部节点' : '最快 ' + value.count + ' 个';
}

export function firstFoundCount(n: number): number {
  return n <= 0 ? 0 : Math.max(2 * n, Math.min(20, 4 * n));
}

export function toggleKeep(selected: string[], name: string): string[] {
  return selected.includes(name) ? selected.filter((s: string): boolean => s !== name) : selected.concat(name);
}

// Keep stale choices available so users can remove them after a refresh.
export function keepChoices(values: string[], selected: string[], countries: boolean = false): KeepChoice[] {
  const preferred = ['DE', 'GB', 'FR', 'US', 'CA', 'NL', 'TR'];
  const counts: Map<string, number> = new Map<string, number>();
  for (const key of values) {
    if (key) {
      counts.set(key, (counts.get(key) ?? 0) + 1);
    }
  }
  for (const item of selected) {
    if (!counts.has(item)) {
      counts.set(item, 0);
    }
  }
  const result: KeepChoice[] = [];
  counts.forEach((count: number, key: string): void => { result.push({ key: key, count: count }); });
  return result.sort((a: KeepChoice, b: KeepChoice): number => {
    const rankA = countries ? preferred.indexOf(a.key) : -1;
    const rankB = countries ? preferred.indexOf(b.key) : -1;
    return b.count - a.count || (rankA < 0 ? 9 : rankA) - (rankB < 0 ? 9 : rankB) || a.key.localeCompare(b.key);
  });
}

export function keepMatches(kinds: KeepKinds, value: KeepTop, i: number): boolean {
  return (!value.protocols.length || value.protocols.includes(kinds.types[i])) &&
    (!value.transports.length || value.transports.includes(kinds.transports[i])) &&
    (!value.security.length || value.security.includes(kinds.security[i]));
}

export function keepCount(kinds: KeepKinds, value: KeepTop): number {
  let count = 0;
  for (let i = 0; i < kinds.types.length; ++i) {
    if (keepMatches(kinds, value, i)) {
      count++;
    }
  }
  return count;
}

// UserProxyTags first, KindProxies second. Empty matches fall through so
// a server rename can never make the profile impossible to start.
export function chosenMember(nodes: string[], kinds: KeepKinds, value: KeepTop, selected: string): string {
  if (value.tags.length) {
    const chosen = new Set<string>(value.tags);
    const first = nodes.find((name: string): boolean => chosen.has(name));
    if (first) {
      return chosen.has(selected) && nodes.includes(selected) ? selected : first;
    }
  }
  if (value.protocols.length || value.transports.length || value.security.length) {
    const index = nodes.indexOf(selected);
    if (index < 0 || !keepMatches(kinds, value, index)) {
      const first = nodes.findIndex((_name: string, i: number): boolean => keepMatches(kinds, value, i));
      if (first >= 0) {
        return nodes[first];
      }
    }
  }
  return nodes.includes(selected) ? selected : nodes[0];
}
