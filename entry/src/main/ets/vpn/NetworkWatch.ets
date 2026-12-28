import { connection } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

enum NetworkReason {
  Default = 1,
  Rejoined = 2,
  Link = 3,
  Capability = 4
}

// Keep network IDs and link data in this observer. Only the online flag and
// a reason code leave it, never addresses, interface names or identifiers.
class Uplink {
  id: number;
  link: string = '';
  bearer: string = 'unknown';
  validated: number = -1;

  constructor(id: number) {
    this.id = id;
  }

  capabilities(caps: connection.NetCapabilities): void {
    const types = caps.bearerTypes;
    if (!types?.length) {
      return;
    }
    if (types.includes(connection.NetBearType.BEARER_WIFI)) {
      this.bearer = 'wifi';
    } else if (types.includes(connection.NetBearType.BEARER_CELLULAR)) {
      this.bearer = 'cellular';
    } else if (types.includes(connection.NetBearType.BEARER_ETHERNET)) {
      this.bearer = 'ethernet';
    } else {
      this.bearer = 'other';
    }
    // HarmonyOS documents VALIDATED as unreliable while checking.
    const flags = caps.networkCap;
    if (flags && !flags.includes(connection.NetCap.NET_CAPABILITY_CHECKING_CONNECTIVITY)) {
      this.validated = flags.includes(connection.NetCap.NET_CAPABILITY_VALIDATED) ? 1 : 0;
    }
  }

  capabilitiesDiffer(other: Uplink): boolean {
    return (this.bearer !== 'unknown' && other.bearer !== 'unknown' && this.bearer !== other.bearer) ||
      (this.validated >= 0 && other.validated >= 0 && this.validated !== other.validated);
  }

  // A transient failure of one query should not erase the other's baseline.
  retainMissing(previous: Uplink): void {
    if (!this.link) {
      this.link = previous.link;
    }
    if (this.bearer === 'unknown') {
      this.bearer = previous.bearer;
    }
    if (this.validated < 0) {
      this.validated = previous.validated;
    }
  }
}

function addressKey(ip: connection.LinkAddress): string {
  return (ip?.address?.address ?? '') + '/' + (ip?.prefixLength ?? '');
}

function linkKey(props: connection.ConnectionProperties): string {
  const addresses = (props.linkAddresses ?? []).map(addressKey).sort();
  const dns = (props.dnses ?? []).map((ip: connection.NetAddress) => ip.address).sort();
  const routes = (props.routes ?? []).map((route: connection.RouteInfo) =>
    [route.interface, addressKey(route.destination), route.hasGateway ? (route.gateway?.address ?? '') : '',
      String(route.isDefaultRoute), String(route.isExcludedRoute ?? false)].join(',')).sort();
  return [props.interfaceName, String(props.mtu), String(props.isIPv4LinkValid), String(props.isIPv6LinkValid),
    addresses.join(','), dns.join(','), routes.join(';')].join('|');
}

export class NetworkWatch {
  private listener?: connection.NetConnection;
  private timer: number = -1;
  private current?: Uplink;
  private lossTimer: number = -1;
  private lost: boolean = false;
  private rejoined: boolean = false;
  private checkingDetails: boolean = false;
  private revision: number = 0;
  private stopped: boolean = false;
  private changed: (online: boolean, reason: number) => void;

  constructor(changed: (online: boolean, reason: number) => void) {
    this.changed = changed;
  }

  start(): void {
    if (this.stopped || this.listener) {
      return;
    }
    this.inspect(this.revision);
    try {
      const listener = connection.createNetConnection();
      this.listener = listener;
      listener.on('netAvailable', (net) => this.available(net.netId));
      listener.on('netLost', (net) => this.loss(net.netId));
      listener.on('netUnavailable', () => this.schedule());
      listener.on('netConnectionPropertiesChange', (info) => {
        if (!this.checkingDetails && this.current?.id === info.netHandle.netId &&
          this.current.link !== linkKey(info.connectionProperties)) {
          this.checkingDetails = true;
          this.schedule();
        }
      });
      listener.on('netCapabilitiesChange', (info) => {
        if (!this.checkingDetails && this.current?.id === info.netHandle.netId) {
          const hint = new Uplink(info.netHandle.netId);
          hint.capabilities(info.netCap);
          if (hint.capabilitiesDiffer(this.current) || (hint.validated >= 0 && this.current.validated < 0) ||
            (hint.bearer !== 'unknown' && this.current.bearer === 'unknown')) {
            this.checkingDetails = true;
            this.schedule();
          }
        }
      });
      listener.register((err) => {
        if (err) {
          hilog.warn(0, 'Hiddify', 'Uplink monitoring unavailable');
        } else if (this.stopped) {
          this.unregister(listener);
        } else if (this.revision === 0) {
          this.schedule(undefined, 0, true);
        }
      });
    } catch {
      hilog.warn(0, 'Hiddify', 'Uplink monitoring unavailable');
    }
  }

  stop(): void {
    this.stopped = true;
    clearTimeout(this.timer);
    clearTimeout(this.lossTimer);
    this.current = undefined;
    if (this.listener) {
      this.unregister(this.listener);
      this.listener = undefined;
    }
  }

  private unregister(listener: connection.NetConnection): void {
    try {
      listener.unregister(() => {});
    } catch {
      // Includes a registration that has not yet completed.
    }
  }

  // Ignore a back-to-back callback replay, but retain an actual interruption
  // shorter than the two samples required to declare the phone offline.
  private loss(id: number): void {
    if (this.stopped) {
      return;
    }
    clearTimeout(this.lossTimer);
    this.lost = false;
    if (this.current?.id === id && id > 0) {
      this.lossTimer = setTimeout(() => { this.lost = true; }, 100);
      this.schedule();
    }
  }

  private available(id: number): void {
    if (this.stopped) {
      return;
    }
    clearTimeout(this.lossTimer);
    this.rejoined = (this.lost || this.rejoined) && id === this.current?.id;
    this.lost = false;
    this.schedule();
  }

  // Callbacks are hints. Confirm changes with two independent reads. The
  // default network can still be stale for several reads after a callback.
  private schedule(candidate?: Uplink, retry: number = 0, initial: boolean = false): void {
    if (this.stopped) {
      return;
    }
    clearTimeout(this.timer);
    const revision = ++this.revision;
    const delay = retry === 0 ? 250 : candidate ? 550 : Math.min(retry * 550, 2200);
    this.timer = setTimeout(() => this.inspect(revision, candidate, retry, initial), delay);
  }

  private async inspect(revision: number, candidate?: Uplink, retry: number = 0,
    initial: boolean = false): Promise<void> {
    if (this.stopped || revision !== this.revision) {
      return;
    }
    let net: connection.NetHandle | undefined = undefined;
    try {
      net = await connection.getDefaultNet();
    } catch {
      // An unavailable service is not evidence of losing connectivity.
    }
    if (this.stopped) {
      return;
    }
    if (!net || !Number.isInteger(net.netId) || net.netId < 0) {
      if (revision === this.revision) {
        this.retry(retry);
      }
      return;
    }
    const next = new Uplink(net.netId);
    if (net.netId > 0) {
      try {
        next.capabilities(await connection.getNetCapabilities(net));
      } catch {
        // A missing capability sample must not synthesize a validation loss.
      }
      try {
        next.link = linkKey(await connection.getConnectionProperties(net));
      } catch {
        // An ID change is still useful if link details are unavailable.
      }
    }
    if (this.stopped) {
      return;
    }
    // The initial read may complete after register(). It can establish a
    // baseline but cannot replace a newer one or emit a handoff.
    if (!this.current) {
      this.current = next;
      if (revision === this.revision) {
        this.finish();
      }
      return;
    }
    if (revision !== this.revision) {
      return;
    }
    if (next.id === this.current.id) {
      next.retainMissing(this.current);
    }
    const reason = this.reason(next);
    if (!reason) {
      this.current = next;
      if (initial) {
        this.finish();
      } else {
        this.retry(retry);
      }
      return;
    }
    if (!candidate || candidate.id !== next.id ||
      (reason === NetworkReason.Link && next.link !== candidate.link) ||
      (reason === NetworkReason.Capability &&
        (next.capabilitiesDiffer(candidate) || !candidate.capabilitiesDiffer(this.current)))) {
      this.retry(retry, next);
      return;
    }
    this.current = next;
    this.finish();
    this.changed(next.id > 0, reason);
    hilog.info(0, 'Hiddify', 'Uplink changed reason=%{public}d bearer=%{public}s', reason,
      next.id > 0 ? next.bearer : 'offline');
  }

  private reason(next: Uplink): number {
    if (!this.current || next.id !== this.current.id) {
      return NetworkReason.Default;
    }
    if (this.rejoined) {
      return NetworkReason.Rejoined;
    }
    if (next.link && this.current.link && next.link !== this.current.link) {
      return NetworkReason.Link;
    }
    return next.capabilitiesDiffer(this.current) ? NetworkReason.Capability : 0;
  }

  private retry(retry: number, candidate?: Uplink): void {
    if (retry < (candidate ? 6 : 4)) {
      this.schedule(candidate, retry + 1);
    } else {
      this.finish();
    }
  }

  private finish(): void {
    clearTimeout(this.lossTimer);
    this.checkingDetails = false;
    this.lost = false;
    this.rejoined = false;
  }
}
