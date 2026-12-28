import { appManager } from '@kit.AbilityKit';
import { process } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
import { validVpnId } from './VpnChannel';

export enum VpnPresence {
  Unknown,
  Alive,
  Absent
}

// A fresh UI process cannot infer a death from a marker left by an older one.
// There is only one owned VPN session. An older asynchronous lookup must never
// overwrite a newer observation, even if it finishes after the next connection.
let observed: string = '';
let revision: number = 0;
let observedAt: number = 0;
let observedPid: number = 0;

// RESOURCE_OVERLIMIT carries a PID but no process name. Only use a PID
// already verified for this session, and never match pre-session reports.
export function observedVpnFault(pid: number, time: number): boolean {
  return observed !== '' && pid === observedPid && time >= observedAt && time <= Date.now();
}

function marker(dir: string, session: string): string {
  return dir && validVpnId(session) ? dir + '/hdy-vpn-live-' + session : '';
}

export function clearVpnLive(dir: string, session: string): void {
  const path = marker(dir, session);
  if (!path) {
    return;
  }
  if (observed.startsWith(path + ':')) {
    observed = '';
  }
  try {
    fileIo.unlinkSync(path);
  } catch {
    // If the directory is read-only, the file may still be writable.
    try {
      fileIo.truncateSync(path, 0);
    } catch {
      // Already removed or inaccessible. Never delay VPN teardown.
    }
  }
}

// Called by the extension before its first Ready. An orderly close removes
// this session's file. A partial PID cannot pass the trailing delimiter check.
export function markVpnLive(dir: string, session: string, pid: number): void {
  const path = marker(dir, session);
  if (!path || !Number.isInteger(pid) || pid <= 0 || pid > 2147483647) {
    return;
  }
  try {
    const data = pid.toString() + ':';
    const file = fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
    try {
      if (fileIo.writeSync(file.fd, data) !== data.length) {
        throw new Error('Incomplete VPN marker');
      }
    } finally {
      fileIo.closeSync(file);
    }
  } catch {
    clearVpnLive(dir, session);
  }
}

// The caller must confirm Absent in a second, separately timed observation.
// A missing marker, a hidden peer or a replacement process is not evidence.
export async function inspectVpn(dir: string, session: string, bundle: string): Promise<VpnPresence> {
  const path = marker(dir, session);
  if (!path || !bundle) {
    return VpnPresence.Unknown;
  }
  const attempt = ++revision;
  try {
    const data = fileIo.readTextSync(path);
    const pid = Number(data.slice(0, -1));
    if (!/^[1-9][0-9]{0,9}:$/.test(data) || pid > 2147483647 || pid === process.pid) {
      return VpnPresence.Unknown;
    }
    const processes = await appManager.getRunningProcessInformation();
    if (attempt !== revision || fileIo.readTextSync(path) !== data ||
      !processes.some((item) => item.pid === process.pid && item.processName === bundle)) {
      return VpnPresence.Unknown;
    }
    const name = bundle + ':vpn';
    const key = path + ':' + name + ':' + data;
    const matches = processes.filter((item) => item.pid === pid || item.processName === name);
    if (matches.length === 1 && matches[0].pid === pid && matches[0].processName === name) {
      if (observed !== key) {
        observedAt = Date.now();
        observedPid = pid;
      }
      observed = key;
      return VpnPresence.Alive;
    }
    if (matches.length === 0 && observed === key) {
      return VpnPresence.Absent;
    }
    observed = '';
  } catch {
    // Missing files and unavailable process information are inconclusive.
  }
  return VpnPresence.Unknown;
}
