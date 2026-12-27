import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
import { AppSettings, databaseName, libraryFiles, LIBRARY_GROUPS, libraryUsed } from './SettingsStore';
import { downloadRules, RuleDownload } from './RuleDownload';
import { ruleFolder, writeAtomic } from './RuleFiles';

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const REVISIONS = /^[0-9a-f]{40}(\+[0-9a-f]{40})?$/;
const LOCK_MS = 5 * 60 * 1000;
const RETRY_MS = 30 * 60 * 1000;
const STORAGE_ERROR = '无法读写规则库，请检查设备存储';
const LOST = '更新已结束，请重新检查规则库';
export const LIBRARY_UPDATED = '已更新';

export interface RuleStatus {
  generation: string;
  revision: string;
  sizes: number[];
  previous: string;
  checked: number;
  installed: number;
  attempted: number;
  failure: string;
  owner: string;
}

export interface RuleVersions {
  cnRevision: string;
  adsRevision: string;
  libraryRevisions?: Record<string, string>;
}

interface SavedState {
  raw: string;
  status: RuleStatus;
}

export function emptyStatus(): RuleStatus {
  return { generation: '', revision: '', sizes: [], previous: '', checked: 0, installed: 0,
    attempted: 0, failure: '', owner: '' };
}

function members(group: string): string[] {
  const files = libraryFiles(group);
  if (files.length) {
    return files;
  }
  throw new Error('没有此规则库');
}

export function isUpdating(status: RuleStatus, now: number): boolean {
  return !!status.owner && now >= status.attempted && now - status.attempted < LOCK_MS;
}

export function isLibraryDue(group: string, config: AppSettings, status: RuleStatus, now: number): boolean {
  const hours = config.ruleUpdateHours ?? 120;
  if (!hours || !libraryUsed(group, config) || isUpdating(status, now)) {
    return false;
  }
  if (status.attempted > status.checked && now >= status.attempted && now - status.attempted < RETRY_MS) {
    return false;
  }
  return !status.checked || now < status.checked || now - status.checked >= hours * 3600000;
}

let opening: Promise<relationalStore.RdbStore> | undefined;

async function open(context: common.Context): Promise<relationalStore.RdbStore> {
  try {
    const store = await relationalStore.getRdbStore(context.getApplicationContext(), {
      name: await databaseName(context, 'rule-library.db'), securityLevel: relationalStore.SecurityLevel.S3, encrypt: true
    });
    await store.executeSql('CREATE TABLE IF NOT EXISTS libraries (kind TEXT PRIMARY KEY, payload TEXT NOT NULL)');
    for (const group of LIBRARY_GROUPS) {
      await store.executeSql('INSERT OR IGNORE INTO libraries (kind, payload) VALUES (?, ?)',
        [group, JSON.stringify(emptyStatus())]);
    }
    return store;
  } catch {
    throw new Error(STORAGE_ERROR);
  }
}

async function db(context: common.Context): Promise<relationalStore.RdbStore> {
  if (!opening) {
    opening = open(context).catch(() => {
      opening = undefined;
      throw new Error(STORAGE_ERROR);
    });
  }
  return opening;
}

async function load(context: common.Context, group: string): Promise<SavedState> {
  const files = members(group);
  try {
    const store = await db(context);
    const rows = await store.queryByStep('SELECT payload FROM libraries WHERE kind=?', [group]);
    try {
      if (!rows.goToNextRow()) {
        throw new Error(STORAGE_ERROR);
      }
      const raw = rows.getString(0);
      const status = JSON.parse(raw) as RuleStatus;
      if (!status || !Array.isArray(status.sizes) ||
        (status.generation && (!UUID.test(status.generation) || !REVISIONS.test(status.revision) ||
        (status.sizes.length !== files.length && !(group === 'ads' && status.sizes.length === 2)))) ||
        (status.previous && !UUID.test(status.previous))) {
        throw new Error(STORAGE_ERROR);
      }
      return { raw: raw, status: status };
    } finally {
      rows.close();
    }
  } catch {
    throw new Error(STORAGE_ERROR);
  }
}

// Compare and swap one row. The UI, scheduler extension and VPN may each
// open a different database handle. Never hold a transaction over an HTTP call.
async function publish(context: common.Context, group: string, raw: string, next: RuleStatus): Promise<string> {
  const payload = JSON.stringify(next);
  try {
    const store = await db(context);
    const where = new relationalStore.RdbPredicates('libraries');
    where.equalTo('kind', group).equalTo('payload', raw);
    const count = await store.update({ payload: payload }, where);
    if (count === 1) {
      return payload;
    }
  } catch {
    throw new Error(STORAGE_ERROR);
  }
  throw new Error(LOST);
}

function filename(root: string, token: string, name: string): string {
  if (!UUID.test(token)) {
    throw new Error(STORAGE_ERROR);
  }
  return root + '/builtin-' + token + '-' + name;
}

async function present(context: common.Context, group: string, status: RuleStatus): Promise<boolean> {
  // A pre-upgrade ad generation contains two files and cannot supply all
  // threat categories. Use the bundled group until the next full download.
  if (!status.generation || status.sizes.length !== members(group).length) {
    return false;
  }
  try {
    let i = 0;
    for (const name of members(group)) {
      const path = filename(context.filesDir + '/rules', status.generation, name);
      const info = await fileIo.stat(path);
      if (!info.isFile() || !info.size || info.size !== status.sizes[i++]) {
        return false;
      }
    }
    return true;
  } catch {
    return false;
  }
}

async function remove(context: common.Context, group: string, token: string): Promise<void> {
  if (!UUID.test(token)) {
    return;
  }
  for (const name of members(group)) {
    try {
      await fileIo.unlink(filename(context.filesDir + '/rules', token, name));
    } catch {
      // An interrupted download may not have written this member yet.
    }
  }
}

export async function libraryStatus(context: common.Context, group: string): Promise<RuleStatus> {
  const state = (await load(context, group)).status;
  if (state.generation && !await present(context, group, state)) {
    state.failure = '本地文件不完整，已使用随包规则，请重新更新';
    state.generation = '';
    state.revision = '';
    state.checked = 0;
  }
  return state;
}

export async function ruleVersions(context: common.Context, config: AppSettings): Promise<RuleVersions> {
  const result: RuleVersions = { cnRevision: '', adsRevision: '' };
  const versions: Record<string, string> = {};
  for (const group of LIBRARY_GROUPS) {
    if (libraryUsed(group, config)) {
      try {
        const current = await libraryStatus(context, group);
        if (group === 'cn') {
          result.cnRevision = current.generation;
        } else if (group === 'ads') {
          result.adsRevision = current.generation;
        } else if (current.generation) {
          versions[group] = current.generation;
        }
      } catch {
        // The bundled set is independent of update storage.
      }
    }
  }
  if (Object.keys(versions).length > 0) {
    result.libraryRevisions = versions;
  }
  return result;
}

async function stage(context: common.Context, group: string, token: string, update: RuleDownload): Promise<number[]> {
  const names = members(group);
  if (!REVISIONS.test(update.revision) || update.files.length !== names.length) {
    throw new Error('规则库文件不完整');
  }
  const dir = await ruleFolder(context);
  const sizes: number[] = [];
  for (let i = 0; i < names.length; i++) {
    const file = update.files[i];
    if (file.name !== names[i] || !file.data.byteLength) {
      throw new Error('规则库文件不完整');
    }
    await writeAtomic(filename(dir, token, names[i]), file.data);
    sizes.push(file.data.byteLength);
  }
  return sizes;
}

export async function updateLibrary(context: common.Context, group: string, automatic?: AppSettings,
  stopped: () => boolean = (): boolean => false): Promise<string> {
  const saved = await load(context, group);
  const old = saved.status;
  const now = Date.now();
  if (isUpdating(old, now) || stopped()) {
    return '正在更新';
  }
  const valid = await present(context, group, old);
  if (automatic) {
    const schedule = JSON.parse(saved.raw) as RuleStatus;
    if (old.generation && !valid) {
      schedule.checked = 0;
      if (!schedule.failure) {
        schedule.attempted = 0;
      }
    }
    if (!isLibraryDue(group, automatic, schedule, now)) {
      return '';
    }
  }
  const token = util.generateRandomUUID().toLowerCase();
  const claim = JSON.parse(saved.raw) as RuleStatus;
  claim.owner = token;
  claim.attempted = now;
  const claimed = await publish(context, group, saved.raw, claim);
  let errorText = STORAGE_ERROR;
  let staged = false;
  try {
    if (old.owner) {
      await remove(context, group, old.owner);
    }
    let result: RuleDownload;
    try {
      result = await downloadRules(group, valid ? old.revision : '');
    } catch (reason) {
      errorText = (reason as Error).message || '下载失败，请稍后重试';
      throw new Error(errorText);
    }
    if (stopped()) {
      throw new Error(LOST);
    }
    if (result.files.length > 0) {
      staged = true;
      const sizes = await stage(context, group, token, result);
      claim.previous = old.generation;
      claim.revision = result.revision;
      claim.generation = token;
      claim.installed = Date.now();
      claim.sizes = sizes;
    } else if (!valid || result.revision !== old.revision) {
      throw new Error(LOST);
    }
    if (stopped()) {
      throw new Error(LOST);
    }
    claim.checked = Date.now();
    claim.failure = '';
    claim.owner = '';
    await publish(context, group, claimed, claim);
    if (staged) {
      // Keep one prior generation for readers starting a VPN during a swap.
      await remove(context, group, old.previous);
    }
    return staged ? LIBRARY_UPDATED : '已是最新';
  } catch {
    if (staged) {
      await remove(context, group, token);
    }
    if (!stopped()) {
      old.attempted = now;
    }
    old.owner = '';
    old.failure = stopped() ? '更新已暂停' : errorText;
    await publish(context, group, claimed, old);
    throw new Error(old.failure);
  }
}
