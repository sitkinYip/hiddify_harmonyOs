import { process } from '@kit.ArkTS';
import { connection } from '@kit.NetworkKit';
import core from 'libhiddify.so';
import { OwnerBinding, loadOwnerBindings, ownerBindingsExpiry, ownerBundle } from '../settings/OwnerBindings';
import { RouteRule } from '../settings/SettingsStore';
import { TUN_ADDRESS, TUN_ADDRESS6 } from './VpnChannel';

export function ruleApplications(rules: RouteRule[]): string[] {
  const names = new Set<string>();
  for (const rule of rules) {
    if (rule.enabled && rule.packageNames) {
      for (const name of rule.packageNames) {
        names.add(name);
      }
    }
  }
  return Array.from(names);
}

// A positive but unrelated UID can follow the ordinary policy. Unknown is
// separate so the engine can keep an unverified flow off direct routes.
export function identifySource(entries: OwnerBinding[], protocol: number, localAddress: string, localPort: number,
  remoteAddress: string, remotePort: number): string {
  const family = localAddress === TUN_ADDRESS ? 1 : (localAddress === TUN_ADDRESS6 ? 2 : 0);
  if (!family || (protocol !== 6 && protocol !== 17) || !remoteAddress ||
    (family === 2) !== remoteAddress.includes(':') ||
    !Number.isInteger(localPort) || localPort < 1 || localPort > 65535 ||
    !Number.isInteger(remotePort) || remotePort < 1 || remotePort > 65535) {
    return '';
  }
  try {
    const type = protocol === 6 ? connection.ProtocolType.PROTO_TYPE_TCP : connection.ProtocolType.PROTO_TYPE_UDP;
    const local: connection.NetAddress = { address: localAddress, family: family, port: localPort };
    const remote: connection.NetAddress = { address: remoteAddress, family: family, port: remotePort };
    const uid = connection.getConnectOwnerUidSync(type, local, remote);
    if (!Number.isSafeInteger(uid) || uid < 0 || uid > 2147483647) {
      return '';
    }
    if (uid === process.uid) {
      return '#self';
    }
    if (!entries.some((entry: OwnerBinding): boolean => entry.uid === uid)) {
      return '#other';
    }
    return ownerBundle(entries, uid) || '#stale';
  } catch {
    return '';
  }
}

// One immutable snapshot per engine. Do not switch a running lookup to a
// newly synced UID before the accompanying routing policy is rebuilt.
export class SourceRules {
  private attached: boolean = false;
  private generation: number = 0;

  async prepare(filesDir: string, names: string[]): Promise<OwnerBinding[]> {
    const entries = (await loadOwnerBindings(filesDir)).filter((entry: OwnerBinding): boolean =>
      names.includes(entry.bundleName));
    if (entries.length !== names.length || entries.some((entry: OwnerBinding): boolean =>
      ownerBundle(entries, entry.uid) !== entry.bundleName)) {
      return [];
    }
    return entries;
  }

  attach(entries: OwnerBinding[]): boolean {
    const expires = ownerBindingsExpiry(entries);
    if (expires <= Date.now() || this.attached) {
      return false;
    }
    const generation = ++this.generation;
    this.attached = core.registerOwnerFinder((protocol: number, localAddress: string, localPort: number,
      remoteAddress: string, remotePort: number): string => {
      if (!this.attached || generation !== this.generation) {
        return '';
      }
      return identifySource(entries, protocol, localAddress, localPort, remoteAddress, remotePort);
    });
    return this.attached;
  }

  detach(): void {
    if (this.attached) {
      this.attached = false;
      core.unregisterOwnerFinder();
    }
  }
}
