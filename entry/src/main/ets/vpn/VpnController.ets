import { ApplicationStateChangeCallback, common, Want } from '@kit.AbilityKit';
import { process, util } from '@kit.ArkTS';
import { BusinessError, commonEventManager } from '@kit.BasicServicesKit';
import { vpnExtension } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { TunnelNotice } from '../notifications/TunnelNotice';
import { HttpsProbe, TunnelStats } from './HttpsProbe';
import { NodeClient } from './NodeCommands';
import { LocalProxy } from './LocalProxy';
import { onProxyExit } from './VpnChannel';
import { holdOwner, releaseOwner } from './VpnOwner';
import { COMMAND, Signal, STATUS, listen, notify, unlisten, validVpnId, vpnWant } from './VpnChannel';

export enum VpnState {
  Idle,
  Starting,
  Connected,
  Stopping,
  Failed,
  Reloading,
  Blocked,
  Unconfirmed
}

// API 26 can deadlock or fault in the native VpnObserver finalizer after
// offAuthorizationResult(). Keep one system observer for the UI process,
// and detach only the short-lived ArkTS callback for each session.
let processObserver: vpnExtension.VpnObserver | undefined = undefined;
let awaitingAuthorization: ((granted: boolean) => void) | undefined = undefined;

function observeAuthorization(receive: (granted: boolean) => void): void {
  if (!processObserver) {
    const observer = vpnExtension.createVpnObserver();
    observer.onAuthorizationResult((granted: boolean): void => {
      awaitingAuthorization?.(granted);
    });
    processObserver = observer;
  }
  awaitingAuthorization = receive;
}

export class VpnController {
  proxyMode?: () => boolean;
  onTraffic?: (up: number, down: number) => void;
  private readonly notice: TunnelNotice = new TunnelNotice();
  private notifyEnabled: boolean = false;
  private noticeHold: boolean = false;
  private notifiedSession: string = '';
  private releasing: Promise<void> = Promise.resolve();
  private context?: common.UIAbilityContext;
  private local?: LocalProxy;
  onProviderOffer?: (token: string) => void;
  private providerOffer: string = '';
  onVpnLogin?: (raw: string, session: string) => void;
  private loginSession: string = '';
  private loginRetry: string = '';
  private nodes: NodeClient = new NodeClient();
  private app?: common.ApplicationContext;
  private foreground: boolean = true;
  private readonly lifecycle: ApplicationStateChangeCallback = {
    onApplicationForeground: (): void => this.visibility(true),
    onApplicationBackground: (): void => this.visibility(false)
  };
  private recovery: number = -1;
  private netRevision: number = 0;
  private allowV6: boolean = true;
  private systemDns: boolean = false;
  private onChange: (state: VpnState, detail: string) => void;
  private onStats?: (up: number, down: number) => void;
  private stats: TunnelStats = { up: 0, down: 0, answered: 0 };
  private filesDir: string = '';
  private state: VpnState = VpnState.Idle;
  private bundle: string = '';
  private session: string = '';
  private subscriber?: commonEventManager.CommonEventSubscriber;
  private authorization?: (granted: boolean) => void;
  private ownerChallenge: string = '';
  private probe?: HttpsProbe;
  private checkingStart: boolean = false;
  private providerPending: boolean = false;
  private routeKey: string = '';
  private deadline: number = -1;
  private heartbeat: number = -1;
  private generation: number = 0;
  private stopReason: string = '';
  private restartSession: string = '';
  private guard: boolean = false;
  private queued: string = '';
  private waitingReload: boolean = false;
  private awaitingBlock: boolean = false;
  private unanswered: number = 0;

  constructor(onChange: (state: VpnState, detail: string) => void, onStats?: (up: number, down: number) => void) {
    this.onChange = onChange;
    this.onStats = onStats;
  }

  async attach(context: common.UIAbilityContext): Promise<void> {
    this.context = context;
    this.bundle = context.applicationInfo.name;
    this.filesDir = context.filesDir;
    if (this.subscriber) {
      this.query();
      return;
    }
    const generation = ++this.generation;
    const subscriber = await listen(this.bundle, STATUS, (message) => {
      if (generation === this.generation) {
        this.receive(message);
      }
    });
    if (generation !== this.generation) {
      unlisten(subscriber);
      return;
    }
    this.subscriber = subscriber;
    try {
      this.app = context.getApplicationContext();
      this.app.on('applicationStateChange', this.lifecycle);
    } catch {
      hilog.warn(0, 'Hiddify', 'UI visibility events unavailable');
    }
    this.query();
  }

  detach(): void {
    if (this.local) {
      onProxyExit();
      this.local.close();
      this.local = undefined;
    }
    this.context = undefined;
    this.cancelLoginRetry();
    this.restartSession = '';
    this.generation++;
    try {
      this.app?.off('applicationStateChange', this.lifecycle);
    } catch {
      hilog.warn(0, 'Hiddify', 'UI visibility release failed');
    }
    this.app = undefined;
    unlisten(this.subscriber);
    this.subscriber = undefined;
    this.clearSession(false);
    this.state = VpnState.Idle;
    this.foreground = true;
  }

  async connect(): Promise<void> {
    if (!this.canStart()) {
      return;
    }
    if (!this.subscriber) {
      this.change(VpnState.Failed, '连接服务尚未就绪，请稍后重试');
      return;
    }
    if (this.context && this.proxyMode?.()) {
      this.startLocal(this.context);
      return;
    }
    if (!canIUse('SystemCapability.Communication.NetManager.Vpn')) {
      this.change(VpnState.Failed, '此设备不支持 VPN，请使用真机');
      return;
    }
    const session = util.generateRandomUUID();
    this.cancelLoginRetry();
    this.session = session;
    this.change(VpnState.Starting);
    this.deadline = setTimeout(() => this.requestStop('等待 VPN 授权超时，请重试'), 180000);
    try {
      await holdOwner(this.filesDir, session);
      if (session !== this.session || this.state !== VpnState.Starting) {
        releaseOwner(session);
        return;
      }
      this.authorization = (granted: boolean): void => {
        if (!granted && session === this.session && this.state === VpnState.Starting) {
          this.clearSession();
          this.change(VpnState.Failed, '未获得 VPN 授权');
        }
      };
      observeAuthorization(this.authorization);
      await vpnExtension.startVpnExtensionAbility(vpnWant(this.bundle, session));
    } catch (err) {
      if (session === this.session && this.state === VpnState.Starting) {
        const code = (err as BusinessError).code;
        this.clearSession();
        this.change(VpnState.Failed, code === 201 ? '未获得 VPN 授权' : `VPN 扩展启动失败（${code ?? 0}）`);
      }
    }
  }

  private startLocal(context: common.UIAbilityContext): void {
    this.cancelLoginRetry();
    const session = util.generateRandomUUID();
    this.session = session;
    const local = new LocalProxy(context, session);
    this.local = local;
    local.onRules = (): void => {
      if (this.local === local) {
        this.reload();
      }
    };
    local.onFailure = (detail: string): void => {
      if (this.local === local) {
        this.requestStop(detail);
      }
    };
    local.onProgress = (stage: string): void => {
      if (this.local === local && this.state !== VpnState.Stopping) {
        this.providerProgress(stage);
      }
    };
    local.onLogin = (raw: string): void => {
      if (this.local === local && this.state === VpnState.Connected) {
        this.loginSession = session;
        this.onVpnLogin?.(raw, session);
      }
    };
    local.onStats = (up: number, down: number): void => {
      if (this.local === local) {
        this.onTraffic?.(up, down);
      }
      if (this.local === local && this.foreground) {
        this.onStats?.(up, down);
      }
    };
    onProxyExit((): void => { this.disconnect(); });
    this.change(VpnState.Starting);
    this.applyLocal(local, true);
  }

  private async applyLocal(local: LocalProxy, replace: boolean): Promise<void> {
    this.providerOffer = '';
    this.providerPending = false;
    clearTimeout(this.deadline);
    this.deadline = setTimeout(() => this.requestStop('本地代理启动超时，请重试'), 30000);
    const key = await local.open(replace);
    if (this.local !== local || this.state === VpnState.Stopping) {
      return;
    }
    clearTimeout(this.deadline);
    this.routeKey = key;
    this.providerOffer = '';
    this.change(VpnState.Connected);
    this.flushChanges();
  }

  private async stopLocal(local: LocalProxy, reason: string): Promise<void> {
    onProxyExit();
    this.change(VpnState.Stopping);
    clearTimeout(this.deadline);
    const stopped = await local.close();
    if (this.local !== local) {
      return;
    }
    this.local = undefined;
    const resume = stopped && !reason && this.restartSession === this.session;
    this.restartSession = '';
    this.clearSession(false);
    this.change(stopped && !reason ? VpnState.Idle : VpnState.Failed, stopped ? reason : '本地代理未正常关闭，请重试');
    if (resume && this.state === VpnState.Idle) {
      await this.connect();
    }
  }

  private canStart(): boolean {
    return this.state === VpnState.Idle || this.state === VpnState.Failed;
  }

  disconnect(): Promise<void> {
    this.cancelLoginRetry();
    this.restartSession = '';
    this.queued = '';
    this.requestStop('');
    return Promise.resolve();
  }

  // Only resume the exact session that was active when the change began.
  // Revocation, a manual stop and page destruction always take precedence.
  connectedSession(): string {
    return this.state === VpnState.Connected || this.state === VpnState.Blocked ? this.session : '';
  }

  settingsSession(): string {
    return this.state === VpnState.Reloading ? this.session : this.connectedSession();
  }

  private cancelLoginRetry(): void {
    this.loginSession = '';
    this.loginRetry = '';
  }

  // Only a confirmed prompt from this exact attempt can resume it. A
  // rejected TLS/login handshake cannot finish the check that normally
  // flushes queued settings, so replace its core on the current TUN now.
  retryLogin(session: string): boolean {
    if (!session || session !== this.loginSession || !this.subscriber) {
      return false;
    }
    if (this.state === VpnState.Stopping) {
      this.loginRetry = session;
      return true;
    }
    if (this.state === VpnState.Failed && !this.session) {
      this.cancelLoginRetry();
      this.connect();
      return true;
    }
    if (this.session !== session || this.state === VpnState.Unconfirmed) {
      return false;
    }
    this.cancelLoginRetry();
    if ((this.state === VpnState.Starting || this.state === VpnState.Reloading) &&
      this.checkingStart && !this.awaitingBlock) {
      this.queued = '';
      this.startReload();
      this.waitingReload = true;
      notify(this.bundle, COMMAND, session, Signal.Reload, 'replace');
    } else {
      this.reload(true);
    }
    return true;
  }

  restart(session: string, replaceTunnel: boolean = false): void {
    if (session && this.settingsSession() === session) {
      this.cancelLoginRetry();
      if (this.guard && !replaceTunnel) {
        this.reload(true);
        return;
      }
      this.restartSession = session;
      this.requestStop('');
    }
  }

  reload(replace: boolean = false): void {
    if (!this.session || this.state === VpnState.Stopping || this.state === VpnState.Unconfirmed) {
      return;
    }
    if (this.state === VpnState.Starting || this.state === VpnState.Reloading || this.awaitingBlock) {
      this.queued = replace || this.queued === 'replace' ? 'replace' : 'policy';
      return;
    }
    if (!this.connectedSession()) {
      return;
    }
    if (this.local) {
      this.change(VpnState.Reloading);
      this.applyLocal(this.local, replace);
    } else {
      this.startReload();
      this.waitingReload = true;
      notify(this.bundle, COMMAND, this.session, Signal.Reload, replace ? 'replace' : 'policy');
    }
  }

  private startReload(): void {
    this.providerOffer = '';
    this.nodes.close();
    this.cancelCheck();
    clearInterval(this.heartbeat);
    this.checkingStart = false;
    this.providerPending = false;
    this.change(VpnState.Reloading);
    this.armStartTimeout();
  }

  private flushChanges(): void {
    if (this.queued) {
      const replace = this.queued === 'replace';
      this.queued = '';
      this.reload(replace);
    }
  }

  async nodeCommand(op: string, index: number = -1, detail: string = ''): Promise<string> {
    const session = this.state === VpnState.Connected ? this.session : '';
    if (session && this.local) {
      return this.local.command(op, index, detail);
    }
    return this.nodes.request(this.bundle, session, op, index, detail);
  }

  diagnostics(raw: string): Promise<string> {
    const id = this.state === VpnState.Connected ? this.session : '';
    if (id && this.local) {
      return this.local.command('diagnostic', -1, raw);
    }
    return this.nodes.request(this.bundle, id, 'diagnostic', -1, raw);
  }

  noticeMatches(session: string): boolean {
    return !!session && session === this.session;
  }

  activeRoute(): string {
    return this.state === VpnState.Connected ? this.routeKey : '';
  }

  recheck(): void {
    if (!this.local && this.state === VpnState.Connected && this.foreground) {
      // A node switch may complete while the previous path is being probed.
      this.cancelCheck();
      this.scheduleCheck(0, 0);
    }
  }

  private visibility(visible: boolean): void {
    if (this.foreground === visible) {
      return;
    }
    this.foreground = visible;
    if (!this.session || this.local) {
      return;
    }
    notify(this.bundle, COMMAND, this.session, Signal.Visibility, visible ? 'visible' : 'hidden');
    if (this.state !== VpnState.Connected && this.state !== VpnState.Blocked &&
      this.state !== VpnState.Unconfirmed) {
      return;
    }
    if (!visible) {
      this.cancelCheck();
      clearInterval(this.heartbeat);
      return;
    }
    this.unanswered = 0;
    this.requestStatus();
    this.watchExtension();
    if (this.state === VpnState.Connected) {
      this.scheduleCheck(500, 0);
    }
  }

  private receive(message: commonEventManager.CommonEventData): void {
    const id = message.data;
    if (!id) {
      return;
    }
    const phase = message.code;
    if (phase === Signal.RequestOwner) {
      // Only a live connect() after holdOwner() may answer. A re-attached
      // page or a late authorization following cancellation has no claim.
      if (this.foreground && this.session && this.state === VpnState.Starting && this.authorization &&
        awaitingAuthorization === this.authorization && validVpnId(id)) {
        this.ownerChallenge = id;
        notify(this.bundle, COMMAND, id, Signal.ConfirmOwner, this.session + ':' + process.pid);
      }
      return;
    }
    const ready = phase === Signal.Ready || phase === Signal.AutoReady || phase === Signal.Verified;
    // A recreated UI adopts only an already active session, never a late
    // authorization from a cancelled request. Recheck its data path below.
    if (!this.session && this.state === VpnState.Idle &&
      (ready || phase === Signal.Starting || phase === Signal.Blocked || phase === Signal.Reloading ||
        phase === Signal.Guarding)) {
      this.session = id;
      this.change(VpnState.Starting);
      this.armStartTimeout();
    }
    if (id !== this.session) {
      return;
    }
    this.unanswered = 0;
    if (phase === Signal.NodeResult) {
      this.nodes.receive(message.parameters?.['detail'] as string);
    } else if (phase === Signal.Network) {
      this.networkChanged(Number(message.parameters?.['detail']));
    } else if (phase === Signal.VpnLogin) {
      if (this.state === VpnState.Starting || this.state === VpnState.Connected || this.state === VpnState.Reloading ||
        this.state === VpnState.Blocked || (this.state === VpnState.Stopping && this.stopReason !== '')) {
        this.loginSession = id;
        this.onVpnLogin?.(message.parameters?.['detail'] as string, id);
      }
    } else if (phase === Signal.Stats) {
      if (this.state !== VpnState.Stopping && this.state !== VpnState.Unconfirmed) {
        this.updateStats(message.parameters?.['detail'] as string);
      }
    } else if (phase === Signal.Reply) {
      this.probe?.reply(Number(message.parameters?.['detail']));
    } else if (phase === Signal.Closed) {
      const detail = message.parameters?.['detail'] as string;
      this.finish(this.stopReason || (typeof detail === 'string' ? detail : ''), !!detail && !!this.stopReason);
    } else if (phase === Signal.Closing) {
      this.waitForClose();
    } else if (this.state === VpnState.Stopping) {
      notify(this.bundle, COMMAND, id, Signal.Stop);
    } else if (phase === Signal.Guarding) {
      this.guard = true;
    } else if (phase === Signal.Blocked) {
      this.guard = true;
      this.awaitingBlock = false;
      this.waitingReload = false;
      this.checkingStart = false;
      clearTimeout(this.deadline);
      this.cancelCheck();
      this.nodes.close();
      this.change(VpnState.Blocked, message.parameters?.['detail'] as string);
      this.watchExtension();
      this.flushChanges();
    } else if (phase === Signal.Reloading && !this.awaitingBlock) {
      if (this.state !== VpnState.Reloading) {
        this.startReload();
      }
      this.waitingReload = false;
      this.providerProgress(message.parameters?.['detail'] as string);
    } else if ((this.state === VpnState.Starting || this.state === VpnState.Reloading) &&
      !this.checkingStart && !this.awaitingBlock && !this.waitingReload) {
      if (phase === Signal.Awaiting) {
        const challenge = message.parameters?.['detail'] as string | undefined;
        if (challenge && (challenge !== this.ownerChallenge || !this.foreground)) {
          return;
        }
        this.releaseObserver();
        this.armStartTimeout();
        notify(this.bundle, COMMAND, id, Signal.Activate, typeof challenge === 'string' ? challenge : '');
      } else if (phase === Signal.Starting) {
        this.providerProgress(message.parameters?.['detail'] as string);
      } else if (ready) {
        this.providerOffer = '';
        this.checkingStart = true;
        this.armStartTimeout(phase === Signal.AutoReady);
        const detail = message.parameters?.['detail'] as string;
        const parts: string[] = typeof detail === 'string' ? detail.split(':') : [];
        this.allowV6 = parts[0] !== 'v4';
        this.routeKey = parts.length >= 2 && /^[A-Za-z0-9+/]{43}=$/.test(parts[1]) ? parts[1] : '';
        this.guard = parts[2] === 'guard';
        this.systemDns = parts[3] === 'local';
        this.notifyEnabled = parts[4] === 'notify';
        // The VPN already owns both routes. Ask for the continuous task
        // before DNS/HTTPS checks so a card launch can complete in background.
        this.updateNotice(id, parts[5] === 'hold');
        if (this.providerPending) {
          this.change(VpnState.Starting, '正在验证隧道');
        }
        this.checkStart(id, phase);
      }
    }
  }

  awaitingProvider(token: string): boolean {
    return !!this.session && !!token && this.providerOffer === token && !this.checkingStart &&
      (this.state === VpnState.Starting || this.state === VpnState.Reloading);
  }

  answerProvider(token: string, choice: string): void {
    if (this.awaitingProvider(token) && ['any', 'deep', 'cancel'].includes(choice)) {
      this.providerOffer = 'answered:' + token;
      if (choice !== 'cancel') {
        clearTimeout(this.deadline);
        this.deadline = setTimeout(() => this.requestStop('连接链式代理服务超时，请重试'), 200000);
      }
      if (this.local) {
        this.local.answerProvider(token, choice);
      } else {
        notify(this.bundle, COMMAND, this.session, Signal.ProviderChoice, token + ':' + choice);
      }
    }
  }

  private providerProgress(stage: string): void {
    if (typeof stage === 'string' && stage.startsWith('offer:') && validVpnId(stage.slice(6))) {
      const token = stage.slice(6);
      if (this.foreground && !this.providerOffer) {
        this.providerOffer = token;
        this.change(this.state, '未找到可用的链式代理服务器');
        this.onProviderOffer?.(token);
      }
      return;
    }
    this.providerOffer = '';
    let message: string;
    switch (stage) {
      case 'registering': message = '正在注册 WARP'; break;
      case 'searching': message = '正在查找可用服务器'; break;
      case 'connecting': message = '正在连接链式代理服务'; break;
      default: return;
    }
    if (!this.providerPending) {
      this.providerPending = true;
      clearTimeout(this.deadline);
      // Repeated stage changes must not extend the startup budget.
      this.deadline = setTimeout(() => this.requestStop('连接链式代理服务超时，请重试'), 200000);
    }
    this.change(this.state, message);
  }

  private checkStart(id: string, phase: Signal, delay: number = 800): void {
    if (this.session !== id || (this.state !== VpnState.Starting && this.state !== VpnState.Reloading)) {
      return;
    }
    this.beginCheck((detail: string, bypass: boolean, partial: string) => {
      // Go starts on the last known candidate and selects a live one asynchronously.
      // Keep the original deadline and require actual HTTPS proof on the new path.
      if (phase === Signal.AutoReady && detail && !bypass) {
        this.recovery = setTimeout(() => this.checkStart(id, phase, Math.min(4000, delay * 2)), delay);
        return;
      }
      this.checked(id, detail, phase === Signal.Verified && !bypass, partial);
    });
  }

  private networkChanged(revision: number): void {
    if (!Number.isInteger(revision) || Math.abs(revision) <= Math.abs(this.netRevision)) {
      return;
    }
    this.netRevision = revision;
    if (this.state !== VpnState.Connected) {
      return;
    }
    this.cancelCheck();
    if (revision < 0) {
      this.change(VpnState.Connected, '网络已断开，等待恢复');
    } else {
      this.change(VpnState.Connected, '网络已切换，正在验证连接');
      this.scheduleCheck(1200, 0);
    }
  }

  private beginCheck(done: (detail: string, bypass: boolean, partial: string) => void): void {
    const session = this.session;
    const probe = new HttpsProbe((port: number): void => {
      notify(this.bundle, COMMAND, session, Signal.CheckReply, port.toString());
    }, this.allowV6, this.systemDns);
    this.probe = probe;
    probe.run((detail: string, bypass: boolean, partial: string) => {
      if (this.probe === probe && this.session === session) {
        this.probe = undefined;
        done(detail, bypass, partial);
      }
    });
  }

  private cancelCheck(): void {
    clearTimeout(this.recovery);
    this.probe?.cancel();
    this.probe = undefined;
  }

  private scheduleCheck(delay: number, attempt: number): void {
    clearTimeout(this.recovery);
    if (!this.foreground || this.state !== VpnState.Connected) {
      return;
    }
    this.recovery = setTimeout(() => {
      if (!this.foreground || this.state !== VpnState.Connected || this.probe) {
        return;
      }
      this.beginCheck((detail: string, bypass: boolean, partial: string) => {
        hilog.info(0, 'Hiddify', 'Tunnel recheck success=%{public}d partial=%{public}d', detail ? 0 : 1, partial ? 1 : 0);
        if (bypass) {
          this.requestStop(detail);
        } else if (!detail) {
          this.change(VpnState.Connected, partial);
          // A new two-hop exit can finish warming up after the first request.
          // Bound the retry and leave a stable single-stack path connected.
          if (partial && attempt === 0) {
            this.scheduleCheck(2500, 1);
          }
        } else if (attempt < 3) {
          this.change(VpnState.Connected, '连接暂时不可用，正在重试');
          this.scheduleCheck(2500 * (1 << attempt), attempt + 1);
        } else if (this.guard) {
          this.requestStop(detail);
        } else {
          this.change(VpnState.Connected, detail);
        }
      });
    }, delay);
  }

  private updateStats(detail: string): void {
    try {
      const next = JSON.parse(detail) as TunnelStats;
      if (Number.isFinite(next.up) && Number.isFinite(next.down) && Number.isFinite(next.answered) &&
        next.up >= 0 && next.down >= 0 && next.answered >= 0) {
        this.stats = next;
        this.onTraffic?.(next.up, next.down);
        if (this.notifiedSession === this.session) {
          this.notice.sample(next.up, next.down);
        }
        if (this.foreground) {
          this.onStats?.(next.up, next.down);
        }
      }
    } catch {
      // Ignore malformed samples without changing the connection state.
    }
  }

  private checked(id: string, detail: string, canRecover: boolean, partial: string = ''): void {
    if (id !== this.session || (this.state !== VpnState.Starting && this.state !== VpnState.Reloading)) {
      return;
    }
    if (detail && !canRecover) {
      this.requestStop(detail);
      return;
    }
    clearTimeout(this.deadline);
    this.releaseObserver();
    if (!detail) {
      notify(this.bundle, COMMAND, id, Signal.Verified);
    }
    this.change(VpnState.Connected, detail || partial);
    this.watchExtension();
    if (detail || partial) {
      this.scheduleCheck(2500, 1);
    }
    this.flushChanges();
  }

  private watchExtension(): void {
    clearInterval(this.heartbeat);
    if (!this.foreground) {
      return;
    }
    this.heartbeat = setInterval(() => {
      // A suspended UI may resume after minutes. Count unanswered requests
      // rather than stopping a healthy tunnel based on elapsed wall time.
      if (this.unanswered >= 3 && this.state !== VpnState.Unconfirmed) {
        this.requestStop('VPN 扩展无响应，请重试');
      } else {
        this.unanswered = Math.min(3, this.unanswered + 1);
        this.requestStatus();
      }
    }, 10000);
  }

  private query(): void {
    notify(this.bundle, COMMAND, this.session, Signal.Query);
  }

  private requestStatus(): void {
    // Either direction of the event channel can fail independently. Repeat
    // the idempotent fault request until the extension confirms the block.
    if (this.awaitingBlock) {
      notify(this.bundle, COMMAND, this.session, Signal.Fault);
    }
    this.query();
  }

  private armStartTimeout(automatic: boolean = false): void {
    clearTimeout(this.deadline);
    const reason = automatic ? '连接验证超时，请检查网络或更换节点' : 'VPN 启动超时，请重试';
    this.deadline = setTimeout(() => this.requestStop(reason), 30000);
  }

  private requestStop(reason: string): void {
    if (!this.session || this.state === VpnState.Stopping) {
      return;
    }
    if (this.local) {
      this.stopLocal(this.local, reason);
      return;
    }
    if (reason && this.guard) {
      this.awaitingBlock = true;
      this.cancelCheck();
      this.nodes.close();
      clearTimeout(this.deadline);
      if (this.unanswered >= 3) {
        // Lost IPC is neither evidence of a block nor permission to tear down
        // a potentially live VPN. Explicit disconnect still sends Stop below.
        this.queued = '';
        this.change(VpnState.Unconfirmed, 'VPN 扩展无响应，请检查系统 VPN 状态');
        this.requestStatus();
      } else {
        notify(this.bundle, COMMAND, this.session, Signal.Fault);
        this.deadline = setTimeout(() => this.query(), 5000);
      }
      this.watchExtension();
      return;
    }
    this.stopReason = reason;
    const failedCheck = !!reason && this.checkingStart &&
      (this.state === VpnState.Starting || this.state === VpnState.Reloading);
    this.waitForClose();
    // Fault returns an explicit failure on Closed. A normal system teardown
    // or revocation returns an empty detail and cannot authorize a retry.
    notify(this.bundle, COMMAND, this.session, failedCheck ? Signal.Fault : Signal.Stop, reason ? 'checkLogin' : '');
  }

  private waitForClose(): void {
    if (this.state === VpnState.Stopping) {
      return;
    }
    this.change(VpnState.Stopping);
    this.nodes.close();
    this.cancelCheck();
    clearTimeout(this.deadline);
    clearInterval(this.heartbeat);
    // Give Go time to close its duplicate before asking the OS to unload
    // the extension. Also covers cancellation before the extension exists.
    this.deadline = setTimeout(() => this.finish(this.stopReason), 3500);
  }

  private async finish(reason: string, failedCheck: boolean = false): Promise<void> {
    if (!this.session) {
      return;
    }
    const generation = this.generation;
    const want = vpnWant(this.bundle, this.session);
    const closing = this.session;
    if (!failedCheck) {
      this.cancelLoginRetry();
    }
    if (this.state !== VpnState.Stopping) {
      this.change(VpnState.Stopping);
    }
    this.clearSession();
    const stopError = await this.stopExtension(want);
    reason = reason || stopError;
    if (generation === this.generation) {
      if (stopError) {
        this.cancelLoginRetry();
      }
      const resume = this.restartSession === closing && !reason;
      this.restartSession = '';
      this.change(reason ? VpnState.Failed : VpnState.Idle, reason);
      if (resume && generation === this.generation && this.state === VpnState.Idle) {
        await this.connect();
      } else if (this.loginRetry === closing && generation === this.generation && this.state === VpnState.Failed) {
        this.retryLogin(closing);
      }
    }
  }

  private async stopExtension(want: Want): Promise<string> {
    // The system can still be displaying the authorization dialog. In that case
    // an outstanding stop request must not keep the UI in Stopping indefinitely.
    let timer: number = -1;
    const timeout = new Promise<string>((resolve) => {
      timer = setTimeout(() => resolve('VPN 停止超时，请检查系统设置'), 5000);
    });
    try {
      const request = vpnExtension.stopVpnExtensionAbility(want).then((): string => '');
      return await Promise.race([request, timeout]);
    } catch (err) {
      const code = (err as BusinessError).code;
      return code === 201 ? '' : `VPN 停止失败（${code ?? 0}），请检查系统设置`;
    } finally {
      clearTimeout(timer);
    }
  }

  private async updateNotice(id: string, hold: boolean): Promise<void> {
    if (!this.notifyEnabled) {
      this.stopNotice();
      return;
    }
    if (this.notifiedSession === id && this.noticeHold === hold) {
      return;
    }
    this.stopNotice();
    this.notifiedSession = id;
    this.noticeHold = hold;
    await this.releasing;
    if (this.notifiedSession === id && this.session === id && this.context && this.noticeHold === hold) {
      this.notice.enable(this.bundle, true, false, id, this.context, (): void => {
        if (this.session === id && this.notifiedSession === id && !this.noticeHold &&
          (this.state === VpnState.Connected || this.state === VpnState.Starting ||
            this.state === VpnState.Reloading || this.state === VpnState.Unconfirmed)) {
          hilog.info(0, 'Hiddify', 'Transfer stop requested');
          this.disconnect();
        }
      }, hold);
    }
  }

  private stopNotice(): void {
    if (this.notifiedSession) {
      this.notifiedSession = '';
      this.releasing = this.notice.close();
    }
  }

  private change(state: VpnState, detail: string = ''): void {
    this.state = state;
    if (state === VpnState.Blocked || state === VpnState.Failed || state === VpnState.Idle) {
      this.stopNotice();
    }
    this.onChange(state, detail);
  }

  private clearSession(release: boolean = true): void {
    this.stopNotice();
    this.notifyEnabled = false;
    this.providerOffer = '';
    if (release && this.session) {
      releaseOwner(this.session);
    }
    this.stats = { up: 0, down: 0, answered: 0 };
    this.onStats?.(0, 0);
    clearTimeout(this.deadline);
    clearInterval(this.heartbeat);
    this.releaseObserver();
    this.nodes.close();
    this.cancelCheck();
    this.netRevision = 0;
    this.checkingStart = false;
    this.providerPending = false;
    this.waitingReload = false;
    this.awaitingBlock = false;
    this.ownerChallenge = '';
    this.guard = false;
    this.queued = '';
    this.routeKey = '';
    this.unanswered = 0;
    this.allowV6 = true;
    this.session = '';
    this.stopReason = '';
  }

  private releaseObserver(): void {
    if (awaitingAuthorization === this.authorization) {
      awaitingAuthorization = undefined;
    }
    this.authorization = undefined;
  }
}
