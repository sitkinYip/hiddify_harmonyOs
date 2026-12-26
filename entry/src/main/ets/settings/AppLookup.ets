import { AppEntry, filterApps } from './AppCatalog';
import { KnownApp, KNOWN_APPS } from './KnownApps';

const byBundle = new Map<string, KnownApp>();
const builtIn: AppEntry[] = [];
for (const app of KNOWN_APPS) {
  byBundle.set(app.bundleName, app);
  builtIn.push({ bundleName: app.bundleName, label: app.label });
}

function isBundle(value: string): boolean {
  return value.length <= 128 && /^[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z0-9_]+)+$/.test(value);
}

// Keep original labels searchable even when a personal name is displayed.
// The catalog and custom records are never mutated or merged on disk.
class AppDirectory {
  private apps: Map<string, AppEntry> = new Map<string, AppEntry>();
  private personal: Map<string, AppEntry> = new Map<string, AppEntry>();

  constructor(installed: AppEntry[], custom: AppEntry[], includeOffline: boolean) {
    for (const app of installed) {
      this.apps.set(app.bundleName, app);
    }
    if (includeOffline) {
      for (const app of builtIn) {
        if (!this.apps.has(app.bundleName)) {
          this.apps.set(app.bundleName, app);
        }
      }
    }
    for (const app of custom) {
      this.personal.set(app.bundleName, app);
      if (!this.apps.has(app.bundleName)) {
        this.apps.set(app.bundleName, app);
      }
    }
  }

  private matchesName(app: AppEntry, key: string, exact: boolean): boolean {
    const matches = (label: string): boolean => exact ? label.toLowerCase() === key : label.toLowerCase().includes(key);
    // Catalogs use the ID as a placeholder when no launcher label was available.
    if (app.label !== app.bundleName && matches(app.label)) {
      return true;
    }
    const name = this.personal.get(app.bundleName);
    if (name && name.label !== app.bundleName && matches(name.label)) {
      return true;
    }
    const known = byBundle.get(app.bundleName);
    return known !== undefined && (matches(known.label) || known.aliases.some(matches));
  }

  private display(app: AppEntry): AppEntry {
    const personal = this.personal.get(app.bundleName);
    const known = app.label === app.bundleName ? byBundle.get(app.bundleName) : undefined;
    const label = personal?.label ?? known?.label ?? app.label;
    const icon = app.iconData ?? personal?.iconData;
    if (label === app.label && icon === app.iconData) {
      return app;
    }
    const row: AppEntry = { bundleName: app.bundleName, label: label };
    if (icon) {
      row.iconData = icon;
    }
    return row;
  }

  search(selected: string[], query: string, onlySelected: boolean): AppEntry[] {
    const rows = filterApps(Array.from(this.apps.values()), selected, '', onlySelected);
    const key = query.trim().toLowerCase();
    const results: AppEntry[] = [];
    for (const app of rows) {
      if (!key || app.bundleName.toLowerCase().includes(key) || this.matchesName(app, key, false)) {
        results.push(this.display(app));
      }
    }
    return results;
  }

  lookup(input: string): AppEntry[] {
    const value = input.trim();
    if (!value) {
      return [];
    }
    // A dotted app name can resemble a bundle ID. Only an existing ID with
    // exactly this case takes precedence over a name or alias.
    const direct = this.apps.get(value);
    if (direct) {
      return [this.display(direct)];
    }
    const key = value.toLowerCase();
    const candidates: AppEntry[] = [];
    this.apps.forEach((app: AppEntry): void => {
      if (this.matchesName(app, key, true)) {
        candidates.push(this.display(app));
      }
    });
    if (!candidates.length && isBundle(value)) {
      candidates.push({ bundleName: value, label: value });
    }
    return candidates;
  }
}

export function findApps(installed: AppEntry[], selected: string[], query: string, onlySelected: boolean,
  custom: AppEntry[] = []): AppEntry[] {
  return new AppDirectory(installed, custom, installed.length === 0).search(selected, query, onlySelected);
}

export function lookupApp(installed: AppEntry[], custom: AppEntry[], input: string): AppEntry[] {
  return new AppDirectory(installed, custom, true).lookup(input);
}

// Preserve spaces in application names and legacy whitespace-separated bundle lists.
export function appInputs(draft: string): string[] {
  const result: string[] = [];
  for (const part of draft.split(/[\r\n\t,;，；]+/)) {
    const value = part.trim();
    if (value) {
      const words = value.split(/\s+/);
      if (words.length > 1 && words.every(isBundle)) {
        result.push(...words);
      } else {
        result.push(value);
      }
    }
  }
  return Array.from(new Set<string>(result));
}

export interface AppResolution {
  bundles: string[];
  unresolved: string;
  candidates: AppEntry[];
}

// Never infer an ID from a partial search result. Only explicit manual entry
// may fall back to names outside a synced catalog.
export function resolveApps(installed: AppEntry[], draft: string, custom: AppEntry[] = []): AppResolution {
  const bundles = new Set<string>();
  const directory = new AppDirectory(installed, custom, true);
  for (const value of appInputs(draft)) {
    const matches = directory.lookup(value);
    if (matches.length !== 1) {
      return { bundles: [], unresolved: value, candidates: matches };
    }
    bundles.add(matches[0].bundleName);
  }
  return { bundles: Array.from(bundles), unresolved: '', candidates: [] };
}
