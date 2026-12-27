import { abilityAccessCtrl, bundleManager } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';

// Debug-only local evidence. Never take a UID from a subscription, rule,
// picker, or the editable app catalog. Nothing here is shared with the core.
export interface OwnerBinding {
  bundleName: string;
  uid: number;
  accessTokenId: number;
  issuedAt: number;
}

interface Identity {
  bundleName: string;
  uid: number;
  accessTokenId: number;
}

interface OwnerSnapshot {
  version: number;
  issuedAt: number;
  selfUid: number;
  selfTokenId: number;
  bindings: Identity[];
}

export const OWNER_BINDING_TTL_MS: number = 24 * 60 * 60 * 1000;
const FILES = '/data/storage/el2/base/haps/entry/files';
const SELF = 'com.sitkinyip.hiddify';
const SNAPSHOT = /^hdy-owner-[1-9][0-9]{12}-[a-f0-9]{32}\.(pending|json)$/;
const BUNDLE = /^[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z0-9_]+)+$/;

export function ownerBindingsExpiry(bindings: OwnerBinding[]): number {
  return bindings.length ? bindings[0].issuedAt + OWNER_BINDING_TTL_MS : 0;
}

function fresh(issuedAt: number): boolean {
  const age = Date.now() - issuedAt;
  return Number.isSafeInteger(issuedAt) && age >= 0 && age < OWNER_BINDING_TTL_MS;
}

function decode(raw: string, issuedAt: number): OwnerBinding[] {
  const data = JSON.parse(raw) as OwnerSnapshot;
  const app = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION).appInfo;
  if (!data || data.version !== 1 || data.issuedAt !== issuedAt || app.name !== SELF ||
    data.selfUid !== app.uid || data.selfTokenId !== app.accessTokenId ||
    !Array.isArray(data.bindings) || data.bindings.length > 256) {
    throw new Error('Invalid local owner snapshot');
  }
  const names = new Set<string>([SELF]);
  const uids = new Set<number>([app.uid]);
  const tokens = new Set<number>([app.accessTokenId]);
  const result: OwnerBinding[] = [];
  for (const item of data.bindings) {
    if (!item || typeof item.bundleName !== 'string' || item.bundleName.length > 128 ||
      !BUNDLE.test(item.bundleName) || names.has(item.bundleName) ||
      !Number.isSafeInteger(item.uid) || item.uid <= 0 || item.uid > 2147483647 || uids.has(item.uid) ||
      !Number.isSafeInteger(item.accessTokenId) || item.accessTokenId <= 0 ||
      item.accessTokenId > 4294967295 || tokens.has(item.accessTokenId)) {
      throw new Error('Invalid or ambiguous owner');
    }
    names.add(item.bundleName);
    uids.add(item.uid);
    tokens.add(item.accessTokenId);
    result.push({ bundleName: item.bundleName, uid: item.uid, accessTokenId: item.accessTokenId, issuedAt: issuedAt });
  }
  return result;
}

async function readSnapshot(path: string, issuedAt: number): Promise<OwnerBinding[]> {
  try {
    const stat = await fileIo.lstat(path);
    if (!stat.isFile() || stat.size < 1 || stat.size > 65536) {
      throw new Error('Invalid owner snapshot file');
    }
    const raw = await fileIo.readText(path, { length: stat.size });
    // The host serializes only ASCII fields. Never publish a partial transfer.
    if (raw.length !== stat.size) {
      throw new Error('Incomplete owner snapshot');
    }
    return decode(raw, issuedAt);
  } catch {
    // Do not propagate the private file path or JSON parser diagnostics.
    throw new Error('Owner snapshot unavailable');
  }
}

// Use immutable generation names. On concurrent UI and VPN starts, one may
// publish before the other's read/rename. Only retry that exact generation.
async function publish(name: string, issuedAt: number): Promise<OwnerBinding[]> {
  const path = FILES + '/' + name;
  if (name.endsWith('.json')) {
    return readSnapshot(path, issuedAt);
  }
  const ready = path.slice(0, -8) + '.json';
  try {
    const result = await readSnapshot(path, issuedAt);
    await fileIo.rename(path, ready);
    return result;
  } catch {
    return readSnapshot(ready, issuedAt);
  }
}

export async function loadOwnerBindings(filesDir: string): Promise<OwnerBinding[]> {
  if (filesDir !== FILES) {
    return [];
  }
  try {
    const files = (await fileIo.listFile(FILES)).filter((name: string): boolean => SNAPSHOT.test(name)).sort();
    if (files.length === 0) {
      return [];
    }
    const latest = files[files.length - 1];
    const issuedAt = Number(latest.slice(10, 23));
    if (Date.now() < issuedAt) {
      return [];
    }
    const current = fresh(issuedAt);
    const result: OwnerBinding[] = current ? await publish(latest, issuedAt) : [];
    // Keep an empty clear marker until older generations are gone. Never
    // fall back to a stale identity when a newer file cannot be read.
    for (const file of files) {
      if (current && file === latest) {
        continue;
      }
      await fileIo.unlink(FILES + '/' + file).catch((): void => {});
    }
    return result;
  } catch {
    return [];
  }
}

export function ownerBundle(bindings: OwnerBinding[], uid: number): string {
  const match = bindings.find((item: OwnerBinding): boolean => item.uid === uid);
  if (!match || !fresh(match.issuedAt)) {
    return '';
  }
  // A stale token or a denied check invalidates a hit. A granted permission
  // cannot itself prove the current UID still belongs to this package.
  try {
    const state = abilityAccessCtrl.createAtManager().checkAccessTokenSync(match.accessTokenId, 'ohos.permission.INTERNET');
    return state === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED ? match.bundleName : '';
  } catch {
    return '';
  }
}
