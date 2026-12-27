import { bundleManager } from '@kit.AbilityKit';
import { process } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { connection, vpnExtension, VpnExtensionAbility } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CLIENTS, DEADLINE, firstPacket, noVpn, OBSERVER, observerConfig,
  observerWant, TAG, Trial, TRIALS } from './DeviceFixture';
import { EXPECTED } from './ExpectedOwners';

function record(message: string): void {
  hilog.info(0, TAG, '%{public}s', message);
}

function inspect(trial: Trial, expected: number): string {
  let result = 'uid=error';
  try {
    const protocol = trial.tcp ? connection.ProtocolType.PROTO_TYPE_TCP : connection.ProtocolType.PROTO_TYPE_UDP;
    const uid = connection.getConnectOwnerUidSync(protocol, trial.local, trial.remote);
    if (!Number.isSafeInteger(uid) || uid < 0) {
      return 'uid=unknown bundle=unknown';
    }
    result = uid === expected ? 'uid=ok' : 'uid=wrong';
    const bundle = bundleManager.getBundleNameByUidSync(uid);
    return result + ' bundle=' + (!bundle ? 'unknown' : bundle === CLIENTS[trial.client] ? 'ok' : 'wrong');
  } catch (reason) {
    const code = (reason as BusinessError).code;
    return result + (result === 'uid=error' ? ' bundle=unknown' : ' bundle=error') +
      (Number.isInteger(code) ? ' code=' + code : '');
  }
}

// First-time system consent can strip Want parameters. Consume a one-use
// timestamp from this probe's cache instead. Nothing about traffic is persisted.
function consumeClick(directory: string): boolean {
  try {
    const path = directory + '/observer-click';
    const time = Number(fileIo.readTextSync(path));
    fileIo.unlinkSync(path);
    const age = Date.now() - time;
    return Number.isSafeInteger(time) && age >= 0 && age <= DEADLINE;
  } catch {
    return false;
  }
}

export default class ProbeVpn extends VpnExtensionAbility {
  private timer: number = -1;
  private watchdog: number = -1;
  private ended: boolean = false;
  private opened?: vpnExtension.VpnConnection;
  private seen: Set<string> = new Set<string>();
  private buffer: ArrayBuffer = new ArrayBuffer(1500);

  onCreate(): void {
    if (this.context.applicationInfo.name !== OBSERVER || !consumeClick(this.context.cacheDir) || !noVpn()) {
      record('start-blocked');
      this.close(true);
      return;
    }
    if (EXPECTED.length !== 2 || EXPECTED[0] === EXPECTED[1] || EXPECTED.some((uid: number): boolean =>
      !Number.isSafeInteger(uid) || uid <= 0 || uid > 2147483647 || uid === process.uid)) {
      record('invalid-clients');
      this.close(true);
      return;
    }
    this.watchdog = setTimeout((): void => { this.close(true); }, DEADLINE);
    this.create();
  }

  private async create(): Promise<void> {
    try {
      const session = vpnExtension.createVpnConnection(this.context);
      const fd = await session.create(observerConfig());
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
      record('create-failed code=' + String((reason as BusinessError).code));
      this.close(true);
    }
  }

  private poll(fd: number): void {
    if (this.ended) {
      return;
    }
    let count = 0;
    try {
      count = fileIo.readSync(fd, this.buffer);
    } catch (reason) {
      const code = (reason as BusinessError).code;
      if (code !== 13900004 && code !== 13900010 && code !== 13900034) {
        record('read-failed code=' + String(code));
        this.close(true);
        return;
      }
    }
    if (count > 0) {
      const trial = firstPacket(new Uint8Array(this.buffer, 0, count));
      if (trial && !this.seen.has(trial.label)) {
        this.seen.add(trial.label);
        const start = Date.now();
        const result = inspect(trial, EXPECTED[trial.client]);
        record(trial.label + ' ' + result + ' ' + Math.max(0, Date.now() - start) + 'ms');
      }
    }
    if (this.seen.size === TRIALS.length) {
      this.timer = setTimeout((): void => { this.close(true); }, 1000);
    } else {
      this.timer = setTimeout((): void => { this.poll(fd); }, count ? 1 : 15);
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
        record('release-failed code=' + String((reason as BusinessError).code));
      }
    }
    if (requestStop) {
      await vpnExtension.stopVpnExtensionAbility(observerWant()).catch((): void => { record('stop-failed'); });
    }
  }
}
