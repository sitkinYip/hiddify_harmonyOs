import { i18n } from '@kit.LocalizationKit';
import { flagCountries, NODE_REGIONS, nodeRegion } from '../components/NodeRegion';
import { FlagInfo } from '../profiles/NodeDiagnostics';

export interface RegionChoice {
  code: string;
  name: string;
  count: number;
  keywords: string;
}

const names = new Map<string, string>();

function displayName(code: string, english: boolean): string {
  const locale = english ? 'en' : 'zh-Hans';
  const key = locale + code;
  let name = names.get(key);
  if (!name) {
    try {
      name = i18n.System.getDisplayCountry(code, locale) || code;
    } catch {
      name = code;
    }
    names.set(key, name);
  }
  return name;
}

export function regionSummary(codes: string[], english: boolean): string {
  if (!codes.length) {
    return english ? 'Any region' : '不限地区';
  }
  const first = codes.slice(0, 2).map((code: string): string => displayName(code, english)).join(english ? ', ' : '、');
  if (codes.length <= 2) {
    return first;
  }
  return first + (english ? ' +' + (codes.length - 2) : '等 ' + codes.length + ' 个地区');
}

// Use only existing exit observations and the node's name. Neither the server
// location nor the user's flag display style determines the exit.
function exitCodes(flags: FlagInfo[]): Map<number, string> {
  const exits = new Map<number, string>();
  flags.forEach((item: FlagInfo): void => { exits.set(item.index, item.exit); });
  return exits;
}

function regionOf(label: string, exit?: string): string {
  return flagCountries(label, '', exit ?? '', 'exit').main.toUpperCase();
}

export function matchesAutoRegions(nodes: string[], flags: FlagInfo[], regions: string[],
  excluded: number[] = []): boolean {
  if (regions.length === 0) {
    return true;
  }
  const allowed = new Set<string>(regions);
  const skipped = new Set<number>(excluded);
  const exits = exitCodes(flags);
  return nodes.some((label: string, index: number): boolean =>
    !skipped.has(index) && allowed.has(regionOf(label, exits.get(index))));
}

export function regionChoices(nodes: string[], flags: FlagInfo[], selected: string[], english: boolean,
  excluded: number[] = []): RegionChoice[] {
  const counts = new Map<string, number>();
  const skipped = new Set<number>(excluded);
  const exits = exitCodes(flags);
  for (let i = 0; i < nodes.length; ++i) {
    if (skipped.has(i)) {
      continue;
    }
    const code = regionOf(nodes[i], exits.get(i));
    if (code) {
      counts.set(code, (counts.get(code) ?? 0) + 1);
    }
  }
  const picked = new Set<string>(selected);
  const choices = NODE_REGIONS.map((code: string): RegionChoice => {
    const name = displayName(code, english);
    return { code: code, name: name, count: counts.get(code) ?? 0,
      keywords: (code + ' ' + name + ' ' + displayName(code, !english)).toLowerCase() };
  });
  // Keep the order fixed while the user is checking rows.
  return choices.sort((a: RegionChoice, b: RegionChoice): number =>
    Number(b.count > 0) - Number(a.count > 0) || Number(picked.has(b.code)) - Number(picked.has(a.code)) ||
      b.count - a.count || a.name.localeCompare(b.name, english ? 'en' : 'zh-Hans'));
}

export function searchRegions(choices: RegionChoice[], query: string): RegionChoice[] {
  const term = query.trim().toLowerCase();
  if (!term) {
    return choices;
  }
  const code = term.toUpperCase();
  if (/^[a-z]{2}$/.test(term) && NODE_REGIONS.includes(code)) {
    return choices.filter((item: RegionChoice): boolean => item.code === code);
  }
  const alias = nodeRegion(query).toUpperCase();
  return choices.filter((item: RegionChoice): boolean => item.code === alias || item.keywords.includes(term));
}
