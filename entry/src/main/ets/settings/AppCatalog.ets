import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { relationalStore } from '@kit.ArkData';
import { fileIo, picker } from '@kit.CoreFileKit';
import { databaseName } from './SettingsStore';

export interface AppEntry {
  bundleName: string;
  label: string;
  iconData?: string;
}

export interface AppCatalog {
  updated: number;
  apps: AppEntry[];
}

const MAX_BYTES = 2 * 1024 * 1024;
const MAX_APPS = 5000;
const MAX_CUSTOM = 500;
const MAX_LABEL = 100;
const STAGING = '/hiddify-apps.json';
const BUNDLE_NAME = /^[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z0-9_]+)+$/;
const CONTROL = /[\x00-\x1f\x7f-\x9f\u00ad\u061c\u200b-\u200f\u2028-\u202e\u2060-\u206f\ufeff]/;

export function emptyCatalog(): AppCatalog {
  return { updated: 0, apps: [] };
}

function customBundleError(value: string, self: string): string {
  if (typeof value !== 'string' || CONTROL.test(value)) {
    return '请检查应用包名';
  }
  const key = value.trim();
  if (key === self) {
    return '不能添加 Hiddify 本身';
  }
  return key.length <= 128 && BUNDLE_NAME.test(key) ? '' : '请输入完整包名，例如 com.example.app';
}

export function validateCustom(app: AppEntry, self: string): string {
  if (!app || typeof app.label !== 'string' || !app.label.trim()) {
    return '请输入应用名';
  }
  const label = app.label.trim();
  if (CONTROL.test(app.label) || label.startsWith('$string:')) {
    return '请检查应用名';
  }
  if (Array.from(label).length > MAX_LABEL) {
    return '应用名不能超过 ' + MAX_LABEL + ' 个字符';
  }
  return customBundleError(app.bundleName, self);
}

// Only inline, size-bounded PNGs are allowed. Never treat a manifest field
// as a path or network URL. ArkUI handles actual decoding for visible rows.
function usableIcon(value?: string): boolean {
  if (typeof value !== 'string' || value.length < 76 || value.length > 174764 ||
    value.length % 4 !== 0 || !value.startsWith('iVBORw0KGgoAAAANSUhEUg') ||
    !/^[A-Za-z0-9+/]+={0,2}$/.test(value)) {
    return false;
  }
  try {
    const bytes = new util.Base64Helper().decodeSync(value);
    if (bytes.length < 57 || bytes.length > 128 * 1024) {
      return false;
    }
    const header = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const width = header.getUint32(16);
    const height = header.getUint32(20);
    return width > 0 && width <= 512 && height > 0 && height <= 512 &&
      header.getUint32(bytes.length - 12) === 0 && header.getUint32(bytes.length - 8) === 0x49454E44 &&
      header.getUint32(bytes.length - 4) === 0xAE426082;
  } catch {
    return false;
  }
}

export function parseCatalog(raw: string, self: string): AppEntry[] {
  const values = JSON.parse(raw.trim().replace(/^\uFEFF/, '')) as AppEntry[];
  if (!Array.isArray(values) || !values.length || values.length > MAX_APPS) {
    throw new Error('应用清单格式不正确');
  }
  const apps: AppEntry[] = [];
  const seen = new Map<string, AppEntry>();
  for (const item of values) {
    if (!item || typeof item.bundleName !== 'string' || typeof item.label !== 'string') {
      continue;
    }
    const key = item.bundleName.trim();
    if (key === self || key.length > 128 || !BUNDLE_NAME.test(key)) {
      continue;
    }
    const cleaned = item.label.replace(/[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]/g, '').trim();
    const label = Array.from(cleaned).slice(0, MAX_LABEL).join('');
    const previous = seen.get(key);
    if (previous) {
      if (previous.label === key && label && !label.startsWith('$string:')) {
        previous.label = label;
      }
      if (!previous.iconData && usableIcon(item.iconData)) {
        previous.iconData = item.iconData;
      }
      continue;
    }
    const app: AppEntry = { bundleName: key, label: label && !label.startsWith('$string:') ? label : key };
    if (usableIcon(item.iconData)) {
      app.iconData = item.iconData;
    }
    seen.set(key, app);
    apps.push(app);
  }
  if (!apps.length) {
    throw new Error('没有可导入的应用');
  }
  // Prefer entries with a real launcher label. Unlabelled services remain searchable.
  return apps.sort((a: AppEntry, b: AppEntry): number => {
    const group = Number(a.label === a.bundleName) - Number(b.label === b.bundleName);
    return group || a.label.localeCompare(b.label) || a.bundleName.localeCompare(b.bundleName);
  });
}

export function filterApps(source: AppEntry[], selected: string[], query: string, onlySelected: boolean): AppEntry[] {
  const search = query.trim().toLowerCase();
  const checked = new Set<string>(selected);
  const known = new Set<string>();
  const result: AppEntry[] = [];
  for (const app of source) {
    known.add(app.bundleName);
    if ((!onlySelected || checked.has(app.bundleName)) &&
      (!search || app.bundleName.toLowerCase().includes(search) || app.label.toLowerCase().includes(search))) {
      result.push(app);
    }
  }
  for (const id of Array.from(checked)) {
    if (!known.has(id) && (!search || id.toLowerCase().includes(search))) {
      result.unshift({ bundleName: id, label: id });
    }
  }
  return result;
}

export async function readListFile(path: string, limit: number = MAX_BYTES): Promise<string> {
  try {
    const file = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
    try {
      const size = (await fileIo.stat(file.fd)).size;
      if (size <= 0 || size > limit) {
        throw new Error('清单文件过大或为空');
      }
      const buffer = new ArrayBuffer(size);
      let offset = 0;
      while (offset < size) {
        const part = new ArrayBuffer(Math.min(65536, size - offset));
        const n = await fileIo.read(file.fd, part);
        if (n <= 0) {
          throw new Error('清单读取不完整');
        }
        new Uint8Array(buffer).set(new Uint8Array(part, 0, n), offset);
        offset += n;
      }
      return util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buffer));
    } finally {
      await fileIo.close(file);
    }
  } catch {
    throw new Error('清单文件读取失败');
  }
}

// A catalog belongs to this user and device. Keep it separate from VPN settings.
// No filesystem paths, remote image URLs or app metadata are passed to the core.
export class CatalogStore {
  private context: common.UIAbilityContext;
  private db?: relationalStore.RdbStore;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
  }

  private async database(): Promise<relationalStore.RdbStore> {
    if (this.db) {
      return this.db;
    }
    try {
      const db = await relationalStore.getRdbStore(this.context, {
        name: await databaseName(this.context, 'routing-apps.db'), securityLevel: relationalStore.SecurityLevel.S3, encrypt: true
      });
      await db.executeSql('CREATE TABLE IF NOT EXISTS catalog (id INTEGER PRIMARY KEY, updated INTEGER, apps TEXT)');
      await db.executeSql('CREATE TABLE IF NOT EXISTS custom_apps (bundleName TEXT PRIMARY KEY NOT NULL, label TEXT NOT NULL)');
      this.db = db;
      return db;
    } catch {
      throw new Error('无法打开应用清单');
    }
  }

  async listCustom(): Promise<AppEntry[]> {
    try {
      const db = await this.database();
      const rows = await db.queryByStep('SELECT bundleName, label FROM custom_apps ORDER BY label, bundleName');
      try {
        const apps: AppEntry[] = [];
        while (rows.goToNextRow()) {
          apps.push({ bundleName: rows.getString(0), label: rows.getString(1) });
        }
        return apps;
      } finally {
        rows.close();
      }
    } catch {
      throw new Error('无法读取自定义应用');
    }
  }

  async saveCustom(app: AppEntry): Promise<void> {
    const error = validateCustom(app, this.context.applicationInfo.name);
    if (error) {
      throw new Error(error);
    }
    const key = app.bundleName.trim();
    const label = app.label.trim();
    let saved = false;
    try {
      const db = await this.database();
      // Check and write in one statement so concurrent inserts cannot exceed
      // the limit. Exclude the current key to allow renaming at capacity.
      await db.executeSql('INSERT OR REPLACE INTO custom_apps (bundleName, label) SELECT ?, ? ' +
        'WHERE (SELECT COUNT(*) FROM custom_apps WHERE bundleName <> ?) < ?', [key, label, key, MAX_CUSTOM]);
      const rows = await db.queryByStep('SELECT 1 FROM custom_apps WHERE bundleName = ?', [key]);
      try {
        saved = rows.goToNextRow();
      } finally {
        rows.close();
      }
    } catch {
      throw new Error('无法保存自定义应用');
    }
    if (!saved) {
      throw new Error('最多保存 ' + MAX_CUSTOM + ' 个自定义应用');
    }
  }

  async deleteCustom(bundleName: string): Promise<void> {
    const error = customBundleError(bundleName, this.context.applicationInfo.name);
    if (error) {
      throw new Error(error);
    }
    try {
      const db = await this.database();
      await db.executeSql('DELETE FROM custom_apps WHERE bundleName = ?', [bundleName.trim()]);
    } catch {
      throw new Error('无法删除自定义应用');
    }
  }

  private async replace(path: string): Promise<AppCatalog> {
    try {
      const list = parseCatalog(await readListFile(path), this.context.applicationInfo.name);
      const db = await this.database();
      const now = Date.now();
      await db.executeSql('INSERT OR REPLACE INTO catalog (id, updated, apps) VALUES (1, ?, ?)',
        [now, JSON.stringify(list)]);
      return { updated: now, apps: list };
    } catch {
      throw new Error('请使用 bm 导出的 JSON 应用清单，文件不能超过 2 MB');
    }
  }

  async importPending(): Promise<AppCatalog | undefined> {
    try {
      const path = this.context.cacheDir + STAGING;
      if (!await fileIo.access(path)) {
        return undefined;
      }
      try {
        return await this.replace(path);
      } finally {
        await fileIo.unlink(path);
      }
    } catch {
      throw new Error('无法导入本机清单');
    }
  }

  async load(): Promise<AppCatalog> {
    try {
      const pending = await this.importPending();
      if (pending) {
        return pending;
      }
      const db = await this.database();
      const rows = await db.queryByStep('SELECT updated, apps FROM catalog WHERE id=1');
      try {
        if (rows.goToNextRow()) {
          return { updated: rows.getLong(0), apps: parseCatalog(rows.getString(1), this.context.applicationInfo.name) };
        }
        return emptyCatalog();
      } finally {
        rows.close();
      }
    } catch {
      throw new Error('无法读取应用清单');
    }
  }

  async choose(): Promise<AppCatalog | undefined> {
    const files = await new picker.DocumentViewPicker(this.context).select({
      maxSelectNumber: 1, fileSuffixFilters: ['.json']
    });
    return files.length ? this.replace(files[0]) : undefined;
  }

  async clear(): Promise<void> {
    try {
      const db = await this.database();
      await db.executeSql('DELETE FROM catalog');
      await fileIo.unlink(this.context.cacheDir + STAGING).catch((): void => {});
    } catch {
      throw new Error('无法移除应用清单');
    }
  }

  async close(): Promise<void> {
    try {
      await this.db?.close();
    } catch {
      // The application may already be closing.
    }
    this.db = undefined;
  }
}
