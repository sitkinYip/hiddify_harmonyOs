import { connection } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

// A default-network observer follows the physical uplink, not vpn-tun.
// Network IDs are strictly local. Only a signed revision crosses processes.
export class NetworkWatch {
  private listener?: connection.NetConnection;
  private timer: number = -1;
  private current: number = -1;
  private lost: boolean = false;
  private stopped: boolean = false;
  private changed: (online: boolean) => void;

  constructor(changed: (online: boolean) => void) {
    this.changed = changed;
  }

  start(): void {
    this.inspect();
    try {
      const listener = connection.createNetConnection();
      this.listener = listener;
      listener.on('netAvailable', () => this.schedule());
      listener.on('netLost', (net: connection.NetHandle) => {
        if (net.netId === this.current) {
          this.lost = true;
        }
        this.schedule();
      });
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

  private schedule(): void {
    if (this.stopped) {
      return;
    }
    clearTimeout(this.timer);
    this.timer = setTimeout(() => this.inspect(), 600);
  }

  private inspect(): void {
    if (this.stopped) {
      return;
    }
    try {
      const net = connection.getDefaultNetSync();
      const previous = this.current;
      const wasLost = this.lost;
      this.current = net.netId;
      this.lost = false;
      if (previous === -1 || (previous === this.current && !wasLost)) {
        return;
      }
      const online = this.current > 0;
      hilog.info(0, 'Hiddify', 'Uplink changed bearer=%{public}s', online ? this.bearer(net) : 'offline');
      this.changed(online);
    } catch {
      // An unavailable service is not evidence of losing connectivity.
    }
  }

  private bearer(net: connection.NetHandle): string {
    try {
      const types = connection.getNetCapabilitiesSync(net).bearerTypes;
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
