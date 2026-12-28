import { connection } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

// A default-network observer follows the physical uplink, not vpn-tun.
// Network IDs are strictly local. Only a signed revision crosses processes.
export class NetworkWatch {
  private listener?: connection.NetConnection;
  private timer: number = -1;
  private current: number = -1;
  private revision: number = 0;
  private stopped: boolean = false;
  private changed: (online: boolean) => void;

  constructor(changed: (online: boolean) => void) {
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
      listener.on('netAvailable', () => this.schedule());
      listener.on('netLost', () => this.schedule());
      listener.on('netUnavailable', () => this.schedule());
      listener.register((err) => {
        if (err) {
          hilog.warn(0, 'Hiddify', 'Uplink monitoring unavailable');
        } else if (this.stopped) {
          this.unregister(listener);
        } else {
          this.schedule();
        }
      });
    } catch {
      hilog.warn(0, 'Hiddify', 'Uplink monitoring unavailable');
    }
  }

  stop(): void {
    this.stopped = true;
    clearTimeout(this.timer);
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

  // A loss notification can arrive after the same Wi-Fi is already back.
  // Coalesce hints, then verify the system default twice before resetting
  // DNS and asking the automatic selector to re-test the current route.
  private schedule(candidate: number = -1, retry: number = 0): void {
    if (this.stopped) {
      return;
    }
    clearTimeout(this.timer);
    const revision = ++this.revision;
    this.timer = setTimeout(() => this.inspect(revision, candidate, retry), retry === 0 ? 250 : 550);
  }

  private async inspect(revision: number, candidate: number = -1, retry: number = 0): Promise<void> {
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
      if (retry < 3 && revision === this.revision) {
        this.schedule(-1, retry + 1);
      }
      return;
    }
    // The initial read may complete after register(). It can establish a
    // baseline but cannot replace a newer one or emit a handoff.
    if (this.current < 0) {
      this.current = net.netId;
      return;
    }
    if (revision !== this.revision) {
      return;
    }
    if (net.netId === this.current) {
      // netLost can precede the system default actually being cleared.
      if (retry === 0) {
        this.schedule(this.current, 1);
      }
      return;
    }
    if (net.netId !== candidate) {
      if (retry < 3) {
        this.schedule(net.netId, retry + 1);
      }
      return;
    }
    this.current = net.netId;
    const online = this.current > 0;
    this.changed(online);
    const bearer = online ? await this.bearer(net) : 'offline';
    hilog.info(0, 'Hiddify', 'Uplink changed bearer=%{public}s', bearer);
  }

  private async bearer(net: connection.NetHandle): Promise<string> {
    try {
      const types = (await connection.getNetCapabilities(net)).bearerTypes;
      if (types.includes(connection.NetBearType.BEARER_WIFI)) {
        return 'wifi';
      }
      if (types.includes(connection.NetBearType.BEARER_CELLULAR)) {
        return 'cellular';
      }
      if (types.includes(connection.NetBearType.BEARER_ETHERNET)) {
        return 'ethernet';
      }
    } catch {
      return 'unknown';
    }
    return 'other';
  }
}
