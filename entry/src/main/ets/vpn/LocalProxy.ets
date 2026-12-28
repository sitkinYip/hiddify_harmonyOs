import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { commonEventManager } from '@kit.BasicServicesKit';
import core from 'libhiddify.so';
import { ProfileStore, CHAIN_ERRORS } from '../profiles/ProfileStore';
import { effectiveSettings, loadSettings, localProxyOpen } from '../settings/SettingsStore';
import { NoticeStyle } from '../notifications/TransferTask';
import { TunnelNotice } from '../notifications/TunnelNotice';
import { NetworkWatch } from './NetworkWatch';
import { SessionNodes } from './NodeCommands';
import { COMMAND, Signal, listen, unlisten } from './VpnChannel';

interface LocalStatus {
  code: number;
  provider?: string;
  deepSearch?: boolean;
}

interface LocalStats {
  stopped: number;
  up: number;
  down: number;
}

interface LoginCheck {
  vpn?: Object[];
}

// No VPN ability, descriptor, route, VPN authorization or system HTTPS probe.
// This service and the UI own the same process. The OS closes its listeners
// even if the ability is killed without an onDestroy callback.
export class LocalProxy {
  onFailure: (reason: string) => void = (): void => {};
  onLogin: (raw: string) => void = (): void => {};
  onProgress: (stage: string) => void = (): void => {};
  onRules: () => void = (): void => {};
  onStats: (up: number, down: number) => void = (): void => {};
  private context: common.UIAbilityContext;
  private session: string;
  private network: NetworkWatch = new NetworkWatch((online: boolean, reason: number): void => {
    if (online && this.nodes && !this.closed) {
      this.networkChanged(reason);
    }
  });
  private watching: boolean = false;
  private updates?: commonEventManager.CommonEventSubscriber;
  private notice: TunnelNotice = new TunnelNotice();
  private foreground: boolean = true;
  private notifyEnabled: boolean = false;
  private noticeRevision: number = 0;
  private resetDismissal: boolean = false;

  set noticeStyle(value: NoticeStyle) {
    this.notice.style = value;
  }
  private nodes?: SessionNodes;
  private loadedProfile: string = '';
  private closed: boolean = false;
  private invoked: boolean = false;
  private epoch: number = 0;
  private sampling: number = -1;
  private lastLogin: string = '';
  private offer: string = '';
  private choice: string = '';
  private wake?: () => void;
  private stopping?: Promise<boolean>;
  private releasingCore?: Promise<boolean>;

  constructor(context: common.UIAbilityContext, session: string) {
    this.context = context;
    this.session = session;
    this.watchRules();
  }

  visibility(visible: boolean): void {
    if (this.closed || this.foreground === visible) {
      return;
    }
    this.foreground = visible;
    if (this.notifyEnabled) {
      this.updateNotice();
    }
  }

  private async updateNotice(): Promise<void> {
    const revision = ++this.noticeRevision;
    // The old publish/cancel may still own the same system notification ID.
    await this.notice.close();
    if (this.closed || revision !== this.noticeRevision) {
      return;
    }
    const bundle = this.context.applicationInfo.name;
    if (this.resetDismissal) {
      // Only an explicit settings change may undo a manual swipe. Keep the
      // reset across rapid off/on changes while cancellation is in flight.
      this.resetDismissal = false;
      this.notice.enable(bundle, false, true, this.session);
    }
    if (this.notifyEnabled && !this.foreground) {
      this.notice.enable(bundle, true, true, this.session);
    }
  }

  private async watchRules(): Promise<void> {
    try {
      const updates = await listen(this.context.applicationInfo.name, COMMAND, (message) => {
        if (!this.closed && message.code === Signal.RulesUpdated) {
          this.onRules();
        }
      });
      if (this.closed) {
        unlisten(updates);
      } else {
        this.updates = updates;
      }
    } catch {
      // A later foreground check still reads the latest rules from disk.
    }
  }

  private async networkChanged(reason: number): Promise<void> {
    try {
      const task: Promise<string> = core.command(JSON.stringify({ op: 'network', index: reason }));
      await task;
    } catch {
      // Network notifications can race an explicit stop.
    }
  }

  command(op: string, index: number, detail: string): Promise<string> {
    if (!this.nodes || this.closed) {
      return Promise.resolve('{"code":19}');
    }
    return this.nodes.local(op, index, detail);
  }

  answerProvider(token: string, choice: string): void {
    if (this.offer && this.offer === token && !this.closed) {
      this.choice = choice;
      this.wake?.();
    }
  }

  private async provider(allowOffer: boolean): Promise<boolean> {
    this.offer = '';
    this.choice = '';
    let retry = 0;
    while (!this.closed) {
      const request: Promise<string> = core.command('{"op":"status","index":-1}');
      const status = JSON.parse(await request) as LocalStatus;
      if (status.code !== 0 || this.closed) {
        break;
      }
      if (this.offer && this.choice === 'any') {
        return false;
      }
      if (status.provider === 'ready') {
        return true;
      }
      if (this.offer) {
        if (this.choice === 'cancel') {
          break;
        }
        if (this.choice === 'deep') {
          this.offer = '';
          this.onProgress('searching');
          const search: Promise<string> = core.command('{"op":"providerSearch","index":-1}');
          if ((JSON.parse(await search) as LocalStatus).code !== 0) {
            break;
          }
          retry = 3;
        } else {
          this.onProgress('offer:' + this.offer);
        }
      } else if (allowOffer && status.deepSearch) {
        allowOffer = false;
        this.offer = util.generateRandomUUID();
        this.onProgress('offer:' + this.offer);
      } else if (status.provider === 'failed') {
        if (retry-- <= 0) {
          break;
        }
      } else {
        this.onProgress(status.provider ?? '');
      }
      await new Promise<void>((resolve) => {
        const timer = setTimeout((): void => resolve(), 1000);
        this.wake = (): void => {
          clearTimeout(timer);
          resolve();
        };
      });
      this.wake = undefined;
    }
    throw new Error('链式代理服务未能建立连接');
  }

  async open(replace: boolean, retried: boolean = false): Promise<string> {
    clearTimeout(this.sampling);
    const epoch = ++this.epoch;
    this.nodes?.close();
    this.nodes = undefined;
    let issue = '无法读取代理设置';
    try {
      const settings = effectiveSettings(await loadSettings(this.context));
      if (settings.serviceMode !== 'proxy' || settings.killSwitch || this.closed) {
        issue = '服务模式已更改，请重新连接';
        throw new Error(issue);
      }
      if (!localProxyOpen(settings) && !settings.allowConnectionFromLan) {
        issue = '请先在入站设置中开启本机端口或局域网共享';
        throw new Error(issue);
      }
      issue = '无法读取配置，请检查当前订阅';
      const store = new ProfileStore(this.context);
      const profile = await store.active();
      settings.bestIndex = profile.bestIndex ?? -1;
      const options = await store.nativeSettings(profile, settings, this.invoked ? this.loadedProfile : '');
      const route = await store.measurementKey(settings);
      const provider = (settings.chainStatus === 'off' && !!profile.hints?.enabled.includes('chain')) ||
        (!!settings.chainStatus && settings.chainStatus !== 'off' && !!settings.chainMode && settings.chainMode !== 'profile');
      if (this.closed) {
        return '';
      }
      issue = '无法应用代理配置，请检查端口和节点';
      let result = 30;
      if (this.invoked && !replace && !provider) {
        const reload: Promise<string> = core.command(JSON.stringify({ op: 'reload', settings: options }));
        result = (JSON.parse(await reload) as LocalStatus).code;
      }
      if (result === 30 && !this.closed) {
        if (this.invoked && !await this.stopCore()) {
          throw new Error(issue);
        }
        if (this.closed) {
          return '';
        }
        if (provider) {
          this.onProgress('connecting');
        }
        this.invoked = true;
        const task: Promise<number> = core.connectWithOptions(-2, profile.content, profile.selected,
          this.context.filesDir, options);
        result = await task;
      }
      if (this.closed) {
        return '';
      }
      if (result !== 0) {
        if (result === 31) {
          issue = '没有符合地区限制的节点，请调整自动选择地区或手选节点';
        } else if (result === 5 || result === 6) {
          issue = '本地代理启动失败，请检查端口是否被占用';
        }
        throw new Error(issue);
      }
      issue = '链式代理服务未能建立连接';
      if (provider && !await this.provider(!retried && settings.chainStatus === 'unblocker')) {
        if (!this.closed && !retried && settings.chainMode === 'psiphon' && settings.psiphonRegion) {
          return this.open(true, true);
        }
        throw new Error(issue);
      }
      if (!this.closed) {
        this.loadedProfile = profile.id + '/' + profile.updatedAt;
        this.nodes = new SessionNodes(store, profile, (): void => this.onFailure('节点切换未能保存，请重新连接'));
        this.lastLogin = '';
        if (this.notifyEnabled !== settings.notify) {
          this.notifyEnabled = settings.notify;
          if (!settings.notify) {
            this.resetDismissal = true;
          }
          this.updateNotice();
        }
        if (!this.watching) {
          this.network.start();
          this.watching = true;
        }
        this.sample(epoch, !!profile.hasVpnLogin);
      }
      return route;
    } catch (err) {
      const detail = (err as Error).message;
      this.onFailure(CHAIN_ERRORS.includes(detail) ? detail : issue);
      return '';
    }
  }

  private async sample(epoch: number, login: boolean): Promise<void> {
    try {
      const task: Promise<string> = core.stats();
      const totals = JSON.parse(await task) as LocalStats;
      if (this.closed || epoch !== this.epoch) {
        return;
      }
      if (totals.stopped === 1) {
        this.onFailure('本地代理已停止，请重试');
        return;
      }
      if (Number.isFinite(totals.up) && Number.isFinite(totals.down)) {
        this.onStats(totals.up, totals.down);
        this.notice.sample(totals.up, totals.down);
      }
      if (login) {
        const check: Promise<string> = core.command('{"op":"vpnNeeds"}');
        const report = JSON.parse(await check) as LoginCheck;
        const detail = report.vpn?.length ?
          JSON.stringify(report.vpn, ['key', 'profile', 'protocol', 'missing', 'changed', 'fingerprint']) : '';
        if (!this.closed && epoch === this.epoch && detail !== this.lastLogin) {
          this.lastLogin = detail;
          if (detail && detail.length < 6400) {
            this.onLogin(detail);
          }
        }
      }
    } catch {
      // Sampling errors do not imply the listener has failed.
    } finally {
      if (!this.closed && epoch === this.epoch) {
        this.sampling = setTimeout(() => this.sample(epoch, login), 1800);
      }
    }
  }

  private stopCore(): Promise<boolean> {
    if (!this.releasingCore) {
      this.releasingCore = this.releaseCore();
    }
    return this.releasingCore;
  }

  private async releaseCore(): Promise<boolean> {
    try {
      const stop: Promise<number> = core.stop();
      return await stop === 0;
    } catch {
      return false;
    } finally {
      this.invoked = false;
      this.releasingCore = undefined;
    }
  }

  close(): Promise<boolean> {
    if (this.stopping) {
      return this.stopping;
    }
    this.closed = true;
    unlisten(this.updates);
    this.updates = undefined;
    this.wake?.();
    clearTimeout(this.sampling);
    this.network.stop();
    this.nodes?.close();
    this.stopping = this.release();
    return this.stopping;
  }

  private async release(): Promise<boolean> {
    const notice = this.notice.close();
    const closed = !this.invoked || await this.stopCore();
    await notice;
    return closed;
  }
}
