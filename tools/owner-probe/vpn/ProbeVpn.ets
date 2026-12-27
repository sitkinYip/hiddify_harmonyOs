import { bundleManager, Want } from '@kit.AbilityKit';
import { process } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { connection, vpnExtension, VpnExtensionAbility } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BUNDLE, classify, fixtureConfig, isolated, probeWant, Sample, SAMPLES } from './OwnerFixture';

function record(message: string): void {
  hilog.info(0, 'HdyOwnerVpn', '%{public}s', message);
}

function inspect(sample: Sample): string {
  let phase = 'lookup';
  try {
    const protocol = sample.tcp ? connection.ProtocolType.PROTO_TYPE_TCP : connection.ProtocolType.PROTO_TYPE_UDP;
    const owner = connection.getConnectOwnerUidSync(protocol, sample.local, sample.remote);
    if (owner < 0) {
      return 'unknown';
    }
    if (owner !== process.uid) {
      return 'wrong-owner';
    }
    phase = 'bundle';
    return bundleManager.getBundleNameByUidSync(owner) === BUNDLE ? 'self' : 'wrong-bundle';
  } catch (reason) {
    return phase + '-' + String((reason as BusinessError).code);
  }
}

// No engine, TUN writes, DNS, uplink sockets, file storage or IPC commands.
export default class ProbeVpn extends VpnExtensionAbility {
  private timer: number = -1;
  private watchdog: number = -1;
  private ended: boolean = false;
  private opened?: vpnExtension.VpnConnection;
  private seen: Set<string> = new Set<string>();
  private buffer: ArrayBuffer = new ArrayBuffer(1500);

  onCreate(want: Want): void {
    const click = want.parameters?.['clicked'];
    const elapsed = typeof click === 'number' ? Date.now() - click : -1;
    if (this.context.applicationInfo.name !== BUNDLE || elapsed < 0 || elapsed > 60000 ||
      !Number.isFinite(elapsed) || !isolated()) {
      record('manual-offline-start-required');
      this.close(true);
      return;
    }
    this.watchdog = setTimeout((): void => { this.close(true); }, 45000);
    this.create();
  }

  private async create(): Promise<void> {
    try {
      const session = vpnExtension.createVpnConnection(this.context);
      const fd = await session.create(fixtureConfig());
      if (this.ended) {
        await session.destroy();
        return;
      }
      this.opened = session;
      if (!Number.isInteger(fd) || fd < 0) {
        record('bad-descriptor');
        this.close(true);
        return;
      }
      record('ready');
      this.poll(fd);
    } catch (reason) {
      record('create-' + String((reason as BusinessError).code));
      this.close(true);
    }
  }

  private poll(fd: number): void {
    if (this.ended) {
      return;
    }
    let count = 0;
    try {
      // The VPN is explicitly non-blocking. Never retain a descriptor after close.
      count = fileIo.readSync(fd, this.buffer);
    } catch (reason) {
      const code = (reason as BusinessError).code;
      if (code !== 13900004 && code !== 13900010 && code !== 13900034) {
        record('read-' + String(code));
        this.close(true);
        return;
      }
    }
    if (count > 0) {
      const sample = classify(new Uint8Array(this.buffer, 0, count));
      if (sample && !this.seen.has(sample.label)) {
        this.seen.add(sample.label);
        const start = Date.now();
        const result = inspect(sample);
        record(sample.label + ' ' + result + ' ' + Math.max(0, Date.now() - start) + 'ms');
      }
    }
    if (this.seen.size === SAMPLES.length) {
      this.timer = setTimeout((): void => { this.close(true); }, 1000);
    } else {
      this.timer = setTimeout((): void => { this.poll(fd); }, count ? 1 : 20);
    }
  }

  onDestroy(): void {
    this.close(false);
  }

  private async close(requestStop: boolean): Promise<void> {
    if (this.ended) {
      return;
    }
    this.ended = true;
    clearTimeout(this.timer);
    clearTimeout(this.watchdog);
    if (this.opened) {
      try {
        await this.opened.destroy();
        record('released samples=' + this.seen.size);
      } catch (reason) {
        record('release-' + String((reason as BusinessError).code));
      }
    }
    if (requestStop) {
      await vpnExtension.stopVpnExtensionAbility(probeWant()).catch((): void => { record('stop-failed'); });
    }
  }
}
