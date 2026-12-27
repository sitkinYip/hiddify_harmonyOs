import { VpnProfile } from './ProfileStore';
import { nodeReport, profileFailure, skippedNodes } from './ProfileReport';

export interface UpdateRow {
  id: string;
  name: string;
  result: string;
  failed: boolean;
  skipped?: number;
  filtered?: number;
  challenge?: string;
  notice?: string;
}

// The database order is the active profile and then the most recently chosen.
// Sort only a presentation copy. Never change which profile the core will load.
export function displayProfiles(items: VpnProfile[], order: string): VpnProfile[] {
  const others = items.slice(1);
  others.sort((a: VpnProfile, b: VpnProfile): number => {
    if (!!a.pinned !== !!b.pinned) {
      return a.pinned ? -1 : 1;
    }
    switch (order) {
      case 'az': return a.name.localeCompare(b.name);
      case 'za': return b.name.localeCompare(a.name);
      case 'newest': return b.updatedAt - a.updatedAt;
      case 'oldest': return a.updatedAt - b.updatedAt;
      default: return 0;
    }
  });
  return items.length ? [items[0]].concat(others) : [];
}

export function needsRestart(before: VpnProfile[], after: VpnProfile[], chainId: string,
  unchanged: string[]): boolean {
  if (!before.length || !after.length) {
    return false;
  }
  if (before[0].id !== after[0].id || before[0].selected !== after[0].selected) {
    return true;
  }
  if (before[0].keepHeader !== after[0].keepHeader ||
    JSON.stringify(before[0].hints) !== JSON.stringify(after[0].hints) ||
    JSON.stringify(before[0].keepTop) !== JSON.stringify(after[0].keepTop)) {
    return true;
  }
  for (const profile of before) {
    if (profile.id === before[0].id || profile.id === chainId) {
      const current = after.find((p: VpnProfile): boolean => p.id === profile.id);
      if (!current || (current.updatedAt !== profile.updatedAt && !unchanged.includes(profile.id))) {
        return true;
      }
    }
  }
  return false;
}

export function pendingUpdate(profile: VpnProfile): UpdateRow {
  return { id: profile.id, name: profile.name, result: '', failed: false };
}

export function savedRow(id: string, name: string, profile: VpnProfile, compact: boolean = false): UpdateRow {
  return {
    id: id, name: name, result: nodeReport(profile.nodes.length, profile.omissions, compact) +
      (profile.downloadNotice ? '，' + profile.downloadNotice : ''), failed: false, notice: profile.downloadNotice,
    skipped: skippedNodes(profile.omissions), filtered: profile.omissions?.filtered ?? 0
  };
}

export function updateSummary(rows: UpdateRow[], importing: boolean = false): string {
  const failures = rows.filter((entry: UpdateRow): boolean => entry.failed).length;
  const done = rows.filter((entry: UpdateRow): boolean => !!entry.result).length;
  const skipped = rows.reduce((sum: number, row: UpdateRow): number => sum + (row.skipped ?? 0), 0);
  const prefix = importing ? '已导入 ' + (done - failures) + ' 份' : '已更新 ' + (done - failures) + ' / ' + rows.length;
  return prefix + (failures ? '，失败 ' + failures + (importing ? ' 份' : '') : '') +
    (skipped ? '，跳过 ' + skipped + ' 个节点' : '');
}

// A run has only one writer. Publish immutable snapshots as each response commits.
// An invalid or expired subscription must not suppress the rest of the run.
export async function refreshBatch(items: VpnProfile[], refresh: (id: string) => Promise<VpnProfile>,
  report: (rows: UpdateRow[], running: string) => void, cancelled: () => boolean): Promise<string[]> {
  const rows = items.map(pendingUpdate);
  const unchanged: string[] = [];
  for (let i = 0; i < items.length && !cancelled(); ++i) {
    const item = items[i];
    report(rows.slice(), item.id);
    let status: UpdateRow;
    try {
      const saved = await refresh(item.id);
      if (saved.contentChanged === false) {
        unchanged.push(item.id);
      }
      status = savedRow(item.id, item.name, saved);
    } catch (reason) {
      if (cancelled()) {
        break;
      }
      status = { id: item.id, name: item.name,
        result: profileFailure((reason as Error)?.message, '更新失败') + '，已保留原配置', failed: true };
    }
    rows[i] = status;
    report(rows.slice(), '');
  }
  return unchanged;
}
