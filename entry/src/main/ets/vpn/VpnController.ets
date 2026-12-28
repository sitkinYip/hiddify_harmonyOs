import { ApplicationStateChangeCallback, common, Want } from '@kit.AbilityKit';
import { process, util } from '@kit.ArkTS';
import { BusinessError, commonEventManager, systemDateTime } from '@kit.BasicServicesKit';
import { vpnExtension } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { NoticeStyle } from '../notifications/TransferTask';
import { TunnelNotice } from '../notifications/TunnelNotice';
import { HttpsProbe, TunnelStats } from './HttpsProbe';
import { VpnIncidents } from './VpnIncidents';
import { VpnFaultWatch } from './VpnFaultWatch';
import { NodeClient } from './NodeCommands';
import { LocalProxy } from './LocalProxy';
import { onProxyExit } from './VpnChannel';
import { holdOwner, releaseOwner } from './VpnOwner';
import { clearVpnLive, inspectVpn, VpnPresence } from './VpnLiveness';
import { COMMAND, Signal, STATUS, listen, notify, unlisten, validVpnId, vpnWant } from './VpnChannel';

export interface CardStartup {
  notify: boolean;
  killSwitch: boolean;
  hold: boolean;
}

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

const PEER_SILENCE_MS = 4000;
const RECOVERY_STABLE_MS = 5 * 60 * 1000;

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
  protectionRequested?: () => boolean;
  onTraffic?: (up: number, down: number) => void;
  readonly incidents: VpnIncidents = new VpnIncidents();
  private faultWatch: VpnFaultWatch = new VpnFaultWatch();
  private readonly notice: TunnelNotice = new TunnelNotice();
  private style: NoticeStyle = { speed: true, names: '' };

  set noticeStyle(value: NoticeStyle) {
    this.style = value;
    this.notice.style = value;
    if (this.local) {
      this.local.noticeStyle = value;
    }
  }

  private notifyEnabled: boolean = false;
  private noticeHold: boolean = false;
  private notifiedSession: string = '';
  private noticeRevision: number = 0;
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
  private filesDir: string = '';
  private state: VpnState = VpnState.Idle;
  private bundle: string = '';
  private session: string = '';
  private subscriber?: commonEventManager.CommonEventSubscriber;
  private authorization?: (granted: boolean) => void;
  private ownerChallenge: string = '';
  private adoption: string = '';
  private cardStart?: CardStartup;
  private preparing: boolean = false;
  private recoveredStartup: boolean = false;
  private probe?: HttpsProbe;
  private checkingStart: boolean = false;
  private providerPending: boolean = false;
  private routeKey: string = '';
  private deadline: number = -1;
  private heartbeat: number = -1;
  private peerCheck: number = -1;
  private peerMarker: string = '';
  private resumeMarker: string = '';
  private generation: number = 0;
  private stopReason: string = '';
  private restartSession: string = '';
  private guard: boolean = false;
  // Keep the requested policy separate from the extension's applied policy.
  private activationGuard: boolean = false;
  private queued: string = '';
  private queuedGuard: boolean = false;
  private waitingReload: string = '';
  private reloadRetry: number = -1;
  private awaitingBlock: boolean = false;
  private unanswered: number = 0;
  private processWatch: number = -1;
  private lastReply: number = 0;
  private confirmedPeer: boolean = false;
  private retriedExit: boolean = false;
  private rearmAt: number = 0;
  private recoveryPending: boolean = false;
  private regionMember: number = 0;
  private regionCountry: number = 0;
  private regionRevision: number = 0;

  constructor(onChange: (state: VpnState, detail: string) => void, onStats?: (up: number, down: number) => void) {
    this.onChange = onChange;
    this.onStats = onStats;
    this.notice.onRemoved = (reason: number): void => this.incidents.noticeLost(reason);
    this.notice.onSuspension = (suspended: boolean, reason: number): void =>
      this.incidents.noticeSuspension(suspended, reason);
  }

  async attach(context: common.UIAbilityContext): Promise<void> {
    this.context = context;
    this.bundle = context.applicationInfo.name;
    this.filesDir = context.filesDir;
    this.incidents.open(this.filesDir);
    this.faultWatch.start(this.bundle, this.incidents);
    if (this.subscriber) {
      this.query(this.adoption);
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
    this.adoption = util.generateRandomUUID();
    this.discoverSession(this.adoption);
  }

  // A page may be recreated midway through a reload. Either direction of
  // the event channel can lose the first message, even with a live TUN.
  private discoverSession(marker: string, attempt: number = 0): void {
    if (this.adoption !== marker || this.session || this.state !== VpnState.Idle) {
      return;
    }
    this.query(marker);
    if (attempt < 2) {
      setTimeout(() => this.discoverSession(marker, attempt + 1), 500 * (attempt + 1));
    }
  }

  detach(): void {
    this.faultWatch.stop();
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

  async connect(card?: CardStartup): Promise<void> {
    if (!this.canStart()) {
      return;
    }
    this.retriedExit = false;
    await this.startSession(card);
  }

  private async startSession(card?: CardStartup, member: number = 0, revision: number = 0, country: number = 0): Promise<void> {
    if (!this.canStart()) {
      return;
    }
    if (!this.subscriber) {
      this.change(VpnState.Failed, '连接服务尚未就绪，请稍后重试');
      return;
    }
    this.adoption = '';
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
    this.recoveryPending = this.retriedExit;
    const fromCard = card !== undefined;
    this.preparing = true;
    this.cardStart = card;
    this.activationGuard = !!card?.killSwitch || !!this.protectionRequested?.();
    this.change(VpnState.Starting, this.retriedExit ? 'VPN 扩展已退出，正在重新连接' : '');
    // A headless card has no authorization page or cancel button. A late
    // grant must never revive a request after this deadline.
    this.deadline = setTimeout(() => this.requestStop(this.retriedExit ? 'VPN 恢复超时，请手动连接' :
      (fromCard ? '卡片启动超时，请在应用内确认 VPN 授权' : '等待 VPN 授权超时，请重试')), fromCard ? 15000 : 180000);
    try {
      const owner = holdOwner(this.filesDir, session, (): void => this.verifyPeer(session));
      if (card?.notify) {
        this.notifyEnabled = true;
        await this.prepareCardNotice(session, card.hold);
      }
      await owner;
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
      this.preparing = false;
      const request = vpnWant(this.bundle, session);
      if (request.parameters && this.activationGuard) {
        request.parameters['expectGuard'] = true;
      }
      if (this.recoveryPending && request.parameters && member > 0 && revision > 0) {
        request.parameters['autoMember'] = member;
        request.parameters['autoCountry'] = country;
        request.parameters['profileRevision'] = revision;
      }
      await vpnExtension.startVpnExtensionAbility(request);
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
    local.noticeStyle = this.style;
    local.visibility(this.foreground);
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
    this.queuedGuard = false;
    this.requestStop('');
    return Promise.resolve();
  }

  // Only resume the exact session that was active when the change began.
  // Revocation, a manual stop and page destruction always take precedence.
  connectedSession(): string {
    return this.state === VpnState.Connected || this.state === VpnState.Blocked ? this.session : '';
  }

  networkRevision(): number {
    return this.netRevision;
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
      this.requestReload(true);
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
      this.queuedGuard = this.queuedGuard || !!this.protectionRequested?.();
      return;
    }
    if (!this.connectedSession()) {
      return;
    }
    if (this.local) {
      this.change(VpnState.Reloading);
      this.applyLocal(this.local, replace);
    } else {
      this.requestReload(replace);
    }
  }

  private requestReload(replace: boolean): void {
    // Both deliveries of a marker must carry the same intent even if the
    // settings page disappears while we wait for the acknowledgement.
    const expectGuard = this.queuedGuard || !!this.protectionRequested?.();
    this.queuedGuard = false;
    this.startReload();
    const marker = util.generateRandomUUID();
    const session = this.session;
    const policy = replace ? 'replace' : 'policy';
    this.waitingReload = marker;
    // Retry a lost command once. The extension coalesces duplicate markers.
    clearTimeout(this.reloadRetry);
    this.reloadRetry = setTimeout(() => {
      if (this.session === session && marker === this.waitingReload && this.state === VpnState.Reloading &&
        !this.awaitingBlock) {
        notify(this.bundle, COMMAND, session, Signal.Reload, policy, marker, expectGuard);
      }
    }, 1200);
    notify(this.bundle, COMMAND, session, Signal.Reload, policy, marker, expectGuard);
  }

  private startReload(): void {
    this.recoveredStartup = false;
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

  visibility(visible: boolean): void {
    if (this.foreground === visible) {
      return;
    }
    this.foreground = visible;
    if (visible) {
      this.notice.foreground();
    }
    if (this.local) {
      this.local.visibility(visible);
      return;
    }
    if (!this.session) {
      return;
    }
    // The system owns the dataTransfer notification. Scope the task to
    // the background, independent of the lifetime of the VPN itself.
    this.updateNotice(this.session, this.noticeHold);
    notify(this.bundle, COMMAND, this.session, Signal.Visibility, visible ? 'visible' : 'hidden');
    if (this.state !== VpnState.Connected && this.state !== VpnState.Blocked &&
      this.state !== VpnState.Unconfirmed) {
      return;
    }
    if (!visible) {
      this.resumeMarker = '';
      this.cancelCheck();
      clearInterval(this.heartbeat);
      return;
    }
    this.unanswered = 0;
    if (this.state === VpnState.Connected || (this.state === VpnState.Unconfirmed && !this.guard)) {
      // The owner may have been frozen while the OS removed the TUN. Require
      // a reply to this foreground transition before sending any HTTPS check.
      // A queued Stats or Verified event predating suspension cannot prove it.
      this.resumeMarker = util.generateRandomUUID();
      if (systemDateTime.getUptime(systemDateTime.TimeType.STARTUP) - this.lastReply >= PEER_SILENCE_MS) {
        this.checkProcess(this.session);
      }
    }
    this.requestStatus();
    this.watchExtension();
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
      // Only the authenticated card command may start without a window.
      if ((this.foreground || this.cardStart) && this.session && this.state === VpnState.Starting && this.authorization &&
        awaitingAuthorization === this.authorization && validVpnId(id)) {
        this.ownerChallenge = id;
        notify(this.bundle, COMMAND, id, Signal.ConfirmOwner, this.session + ':' + process.pid);
      }
      return;
    }
    const ready = phase === Signal.Ready || phase === Signal.AutoReady || phase === Signal.Verified;
    // Only the reply to this attachment's discovery query can adopt a
    // tunnel. In particular a queued Ready after disconnect cannot do so.
    if (!this.session && this.state === VpnState.Idle && this.adoption && message.parameters?.['marker'] === this.adoption &&
      (ready || phase === Signal.Starting || phase === Signal.Blocked || phase === Signal.Reloading ||
        phase === Signal.Guarding)) {
      this.adoption = '';
      this.session = id;
      this.change(VpnState.Starting);
      this.armStartTimeout();
    }
    if (id !== this.session) {
      return;
    }
    this.lastReply = systemDateTime.getUptime(systemDateTime.TimeType.STARTUP);
    if (phase === Signal.PeerAck) {
      if (this.peerMarker && message.parameters?.['detail'] === this.peerMarker) {
        clearTimeout(this.peerCheck);
        this.peerMarker = '';
      }
      if (this.resumeMarker && message.parameters?.['detail'] === this.resumeMarker) {
        this.resumeMarker = '';
        this.scheduleCheck(500, 0);
      }
      return;
    }
    // Ready may precede or replace a lost Reloading event. A delayed
    // response from the previous route cannot validate this reload.
    if (this.waitingReload && (ready || phase === Signal.Reloading)) {
      if (message.parameters?.['marker'] !== this.waitingReload) {
        return;
      }
      clearTimeout(this.reloadRetry);
      if (ready) {
        this.waitingReload = '';
      }
    }
    this.unanswered = 0;
    if (ready && this.state === VpnState.Unconfirmed && !this.resumeMarker && !this.awaitingBlock && !this.guard) {
      // Re-establish the full applied policy and verify HTTPS before reporting
      // a recovered tunnel. A delayed traffic sample cannot reconnect the UI.
      this.checkingStart = false;
      this.change(VpnState.Starting, '正在验证隧道');
    }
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
      // Stats are emitted only by a live Ready core. If a one-shot Ready
      // event was lost, recover its full policy before probing. A sample
      // alone is never sufficient evidence of a working tunnel.
      if ((this.state === VpnState.Starting || this.state === VpnState.Reloading) &&
        !this.checkingStart && !this.awaitingBlock) {
        hilog.info(0, 'Hiddify', 'Startup querying missed ready');
        this.query();
      }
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
      this.waitingReload = '';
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
      this.providerProgress(message.parameters?.['detail'] as string);
    } else if ((this.state === VpnState.Starting || this.state === VpnState.Reloading) &&
      !this.checkingStart && !this.awaitingBlock && !this.waitingReload) {
      if (phase === Signal.Awaiting) {
        const challenge = message.parameters?.['detail'] as string | undefined;
        if (challenge && (challenge !== this.ownerChallenge || (!this.foreground && !this.cardStart))) {
          return;
        }
        if (this.authorization) {
          this.releaseObserver();
          this.armStartTimeout();
        }
        // Guarding can be lost after activation. Fail via Fault so the
        // extension can retain an acquired TUN until explicit disconnect.
        if (this.cardStart?.killSwitch) {
          this.guard = true;
        }
        notify(this.bundle, COMMAND, id, Signal.Activate, typeof challenge === 'string' ? challenge : '',
          '', this.activationGuard);
      } else if (phase === Signal.Starting) {
        this.providerProgress(message.parameters?.['detail'] as string);
      } else if (ready) {
        this.providerOffer = '';
        this.cardStart = undefined;
        this.activationGuard = false;
        this.checkingStart = true;
        if (!this.foreground) {
          notify(this.bundle, COMMAND, id, Signal.Visibility, 'hidden');
        }
        this.armStartTimeout(phase === Signal.AutoReady);
        const detail = message.parameters?.['detail'] as string;
        const parts: string[] = typeof detail === 'string' ? detail.split(':') : [];
        this.allowV6 = parts[0] !== 'v4';
        this.routeKey = parts.length >= 2 && /^[A-Za-z0-9+/]{43}=$/.test(parts[1]) ? parts[1] : '';
        this.guard = parts[2] === 'guard';
        this.systemDns = parts[3] === 'local';
        this.notifyEnabled = parts[4] === 'notify';
        // The extension's applied policy supersedes the card's initial snapshot.
        // An unchanged policy reuses the same task and notification.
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
      this.change(VpnState.Connected, '正在验证网络连接');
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
    if (!this.foreground || this.state !== VpnState.Connected || this.resumeMarker) {
      return;
    }
    this.recovery = setTimeout(() => {
      if (!this.foreground || this.state !== VpnState.Connected || this.probe || this.resumeMarker) {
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
        const member = next.autoMember ?? 0;
        const country = next.autoCountry ?? 0;
        this.regionCountry = Number.isInteger(country) && country > 0 && country <= 0xffff ? country : 0;
        const revision = next.profileRevision ?? 0;
        this.regionMember = Number.isInteger(member) && member > 0 && member <= 4096 ? member : 0;
        this.regionRevision = Number.isSafeInteger(revision) && revision > 0 ? revision : 0;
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
      if (this.retriedExit) {
        this.rearmAt = systemDateTime.getUptime(systemDateTime.TimeType.STARTUP) + RECOVERY_STABLE_MS;
      }
      if (this.recoveryPending) {
        this.incidents.recovered();
      }
    }
    this.recoveryPending = false;
    this.change(VpnState.Connected, detail || partial);
    this.monitorProcess(id);
    this.watchExtension();
    if (detail || partial) {
      this.scheduleCheck(2500, 1);
    }
    this.flushChanges();
  }

  // A dead extension cannot send a final event. Use the existing stream of
  // traffic samples as a cheap liveness signal, including on headless cards.
  // Establish a PID baseline, then poll on silence or to verify a stable recovery.
  private monitorProcess(id: string): void {
    clearInterval(this.processWatch);
    const timer = setInterval((): void => {
      const now = systemDateTime.getUptime(systemDateTime.TimeType.STARTUP);
      if (timer === this.processWatch && this.canRecoverExit(id) &&
        (!this.confirmedPeer || now - this.lastReply >= PEER_SILENCE_MS || (this.rearmAt > 0 && now >= this.rearmAt))) {
        this.checkProcess(id);
      }
    }, 4500);
    this.processWatch = timer;
    this.checkProcess(id);
  }

  private async checkProcess(id: string): Promise<void> {
    const last = this.lastReply;
    const status = await inspectVpn(this.filesDir, id, this.bundle);
    if (!this.canRecoverExit(id)) {
      return;
    }
    if (status === VpnPresence.Alive) {
      if (!this.confirmedPeer) {
        hilog.info(0, 'Hiddify', 'VPN extension process observed');
      }
      this.confirmedPeer = true;
      // Time spent suspended after a crash is not a healthy session. Only
      // return the retry budget while the verified peer is still answering.
      const now = systemDateTime.getUptime(systemDateTime.TimeType.STARTUP);
      if (this.rearmAt > 0 && now >= this.rearmAt && now - this.lastReply < PEER_SILENCE_MS &&
        this.state === VpnState.Connected && !this.resumeMarker && !this.peerMarker) {
        this.retriedExit = false;
        this.rearmAt = 0;
      }
    } else if (status === VpnPresence.Absent && last === this.lastReply) {
      this.query();
      setTimeout(() => this.confirmExit(id, last), 1300);
    }
  }

  private canRecoverExit(id: string): boolean {
    // Missing replies can precede an actual process death. Keep the PID
    // checks running for that session, but never retry a pending VPN block.
    const eligible = this.state === VpnState.Connected || (this.state === VpnState.Unconfirmed && !this.guard);
    return !!id && this.session === id && eligible && !this.local && !!this.context &&
      !this.awaitingBlock && !this.waitingReload && !this.restartSession && !this.proxyMode?.();
  }

  private async confirmExit(id: string, last: number): Promise<void> {
    if (!this.canRecoverExit(id) || last !== this.lastReply) {
      return;
    }
    const status = await inspectVpn(this.filesDir, id, this.bundle);
    if (status !== VpnPresence.Absent || last !== this.lastReply || !this.canRecoverExit(id)) {
      return;
    }
    const policy: CardStartup = { notify: this.notifyEnabled, killSwitch: this.guard, hold: this.noticeHold };
    // Never stop a different extension that might be starting. The OS already
    // released this process's TUN. A short-lived replacement cannot retry.
    hilog.warn(0, 'Hiddify', 'VPN extension exited unexpectedly retry=%{public}d', this.retriedExit ? 0 : 1);
    const member = this.regionMember;
    const country = this.regionCountry;
    const revision = this.regionRevision;
    this.clearSession();
    if (this.retriedExit) {
      this.change(VpnState.Failed, 'VPN 扩展再次退出，请手动连接');
      return;
    }
    this.incidents.failure('VPN 扩展意外退出');
    this.retriedExit = true;
    this.state = VpnState.Idle;
    this.startSession(policy, member, revision, country);
  }

  // Background pages have no periodic heartbeat. A peer close can also
  // precede an orderly shutdown, so first check the independent event
  // channel. A response from this session cancels the pending check.
  private verifyPeer(session: string, attempt: number = 0): void {
    if (!session || this.session !== session || this.state === VpnState.Stopping) {
      return;
    }
    // Process removal can lag socket closure by several seconds. Give the
    // last check at 4.5 s time for its independent 1.3 s confirmation before
    // the fallback stop, regardless of where the periodic timer happens to be.
    if (this.canRecoverExit(session)) {
      this.checkProcess(session);
    }
    clearTimeout(this.peerCheck);
    this.peerMarker = util.generateRandomUUID();
    this.query(this.peerMarker);
    this.peerCheck = setTimeout((): void => {
      if (session !== this.session || this.state === VpnState.Stopping) {
        return;
      }
      if (attempt === 0 || (attempt === 1 && this.canRecoverExit(session))) {
        this.verifyPeer(session, attempt + 1);
        return;
      }
      this.unanswered = 3;
      this.requestStop('VPN 扩展连接已中断，请重试');
    }, attempt === 1 ? 2500 : 2000);
  }

  private watchExtension(): void {
    clearInterval(this.heartbeat);
    if (!this.foreground) {
      return;
    }
    const session = this.session;
    const timer = setInterval(() => {
      if (timer !== this.heartbeat || session !== this.session || !this.foreground) {
        return;
      }
      // A suspended UI may resume after minutes. Count unanswered requests
      // rather than stopping a healthy tunnel based on elapsed wall time.
      if (this.unanswered >= 3 && this.state !== VpnState.Unconfirmed) {
        hilog.warn(0, 'Hiddify', 'Heartbeat missed three replies');
        if (!this.guard && this.state === VpnState.Connected) {
          this.cancelCheck();
          this.nodes.close();
          this.change(VpnState.Unconfirmed, 'VPN 扩展无响应，请检查系统 VPN 状态');
          this.requestStatus();
        } else {
          this.requestStop('VPN 扩展无响应，请重试');
        }
      } else {
        this.unanswered = Math.min(3, this.unanswered + 1);
        this.requestStatus();
      }
    }, 10000);
    this.heartbeat = timer;
  }

  private query(marker: string = ''): void {
    notify(this.bundle, COMMAND, this.session, Signal.Query, this.foreground ? 'visible' : 'hidden', marker);
  }

  private requestStatus(): void {
    // Either direction of the event channel can fail independently. Repeat
    // the idempotent fault request until the extension confirms the block.
    if (this.awaitingBlock) {
      notify(this.bundle, COMMAND, this.session, Signal.Fault);
    }
    this.query(this.resumeMarker);
  }

  private armStartTimeout(automatic: boolean = false): void {
    clearTimeout(this.deadline);
    const reason = automatic ? '连接验证超时，请检查网络或更换节点' : 'VPN 启动超时，请重试';
    const id = this.session;
    const due = systemDateTime.getUptime(systemDateTime.TimeType.STARTUP) + 30000;
    const timer = setTimeout(() => {
      if (this.deadline !== timer || id !== this.session) {
        return;
      }
      // A suspended UI can resume with an overdue timer ahead of the live
      // extension's Ready event. Reconcile once, still requiring HTTPS proof.
      if (!this.recoveredStartup && !this.providerPending && !this.awaitingBlock &&
        systemDateTime.getUptime(systemDateTime.TimeType.STARTUP) - due > 2000) {
        this.recoveredStartup = true;
        this.cancelCheck();
        this.checkingStart = false;
        hilog.info(0, 'Hiddify', 'Startup delayed, querying VPN extension');
        const grace = setTimeout(() => {
          if (this.deadline === grace && this.session === id) {
            this.requestStop(reason);
          }
        }, 2500);
        this.deadline = grace;
        this.query();
        return;
      }
      this.requestStop(reason);
    }, 30000);
    this.deadline = timer;
  }

  private requestStop(reason: string): void {
    if (!this.session || this.state === VpnState.Stopping) {
      return;
    }
    if (this.local) {
      this.stopLocal(this.local, reason);
      return;
    }
    if (this.preparing) {
      // The notification can be stopped before we ever dispatch an extension.
      this.clearSession();
      this.change(reason ? VpnState.Failed : VpnState.Idle, reason);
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
        this.queuedGuard = false;
        this.change(VpnState.Unconfirmed, 'VPN 扩展无响应，请检查系统 VPN 状态');
        this.requestStatus();
      } else {
        notify(this.bundle, COMMAND, this.session, Signal.Fault);
        this.confirmBlock(this.session, 0);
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

  // A card has no foreground heartbeat. A missed Fault or Blocked
  // must not leave an unverified route spinning indefinitely.
  private confirmBlock(session: string, attempts: number): void {
    this.deadline = setTimeout(() => {
      if (!this.awaitingBlock || this.session !== session || this.state === VpnState.Stopping) {
        return;
      }
      if (attempts >= 2) {
        this.change(VpnState.Unconfirmed, 'VPN 扩展无响应，请检查系统 VPN 状态');
      } else {
        this.confirmBlock(session, attempts + 1);
      }
      this.requestStatus();
    }, 5000);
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

  private async requestExtensionStop(want: Want): Promise<string> {
    try {
      await vpnExtension.stopVpnExtensionAbility(want);
      return '';
    } catch (err) {
      const code = (err as BusinessError).code;
      return code === 201 ? '' : `VPN 停止失败（${code ?? 0}），请检查系统设置`;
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
      return await Promise.race([this.requestExtensionStop(want), timeout]);
    } finally {
      clearTimeout(timer);
    }
  }

  // A second card tap can reuse a background process about to be frozen.
  // Request the same transfer task before the first cross-process handshake.
  // A slow notification service must not prevent a VPN start.
  private async prepareCardNotice(id: string, hold: boolean): Promise<void> {
    let timer = -1;
    const timeout = new Promise<void>((resolve) => {
      timer = setTimeout(resolve, 1500);
    });
    try {
      await Promise.race([this.updateNotice(id, hold), timeout]);
    } finally {
      clearTimeout(timer);
    }
  }

  private needsBackgroundNotice(): boolean {
    return !this.foreground && this.notifyEnabled && (this.state === VpnState.Starting ||
      this.state === VpnState.Connected || this.state === VpnState.Reloading || this.state === VpnState.Unconfirmed);
  }

  private async updateNotice(id: string, hold: boolean): Promise<void> {
    if (id !== this.session) {
      return;
    }
    const unchanged = hold === this.noticeHold;
    this.noticeHold = hold;
    if (!this.needsBackgroundNotice()) {
      this.stopNotice();
      return;
    }
    if (this.notifiedSession === id && unchanged) {
      return;
    }
    this.stopNotice();
    const revision = ++this.noticeRevision;
    this.notifiedSession = id;
    await this.releasing;
    if (revision === this.noticeRevision && this.notifiedSession === id && this.session === id && this.context &&
      this.needsBackgroundNotice()) {
      await this.notice.enable(this.bundle, true, false, id, this.context, (): void => {
        if (revision === this.noticeRevision && this.session === id && this.notifiedSession === id && !this.noticeHold &&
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
      this.noticeRevision++;
      this.notifiedSession = '';
      this.releasing = this.notice.close();
    }
  }

  private change(state: VpnState, detail: string = ''): void {
    if (state !== VpnState.Connected && state !== VpnState.Unconfirmed) {
      this.resumeMarker = '';
    }
    if (state !== VpnState.Connected) {
      this.rearmAt = 0;
    }
    if (this.state !== state) {
      if (state === VpnState.Failed || state === VpnState.Unconfirmed) {
        this.incidents.failure(detail);
      } else if (state === VpnState.Blocked && (detail === '请先添加订阅' || detail.startsWith('配置库暂时不可用') ||
        detail.startsWith('暂时无法读取当前配置') || detail.startsWith('暂时无法读取连接设置'))) {
        this.incidents.failure(detail);
      }
      hilog.info(0, 'Hiddify', 'VPN state=%{public}d foreground=%{public}d', state, this.foreground ? 1 : 0);
    }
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
      clearVpnLive(this.filesDir, this.session);
      releaseOwner(this.session);
    }
    clearInterval(this.processWatch);
    this.processWatch = -1;
    this.recoveryPending = false;
    this.resumeMarker = '';
    this.rearmAt = 0;
    this.confirmedPeer = false;
    this.regionMember = 0;
    this.regionCountry = 0;
    this.regionRevision = 0;
    this.lastReply = 0;
    this.onStats?.(0, 0);
    clearTimeout(this.peerCheck);
    this.peerMarker = '';
    clearTimeout(this.deadline);
    clearInterval(this.heartbeat);
    this.releaseObserver();
    this.nodes.close();
    this.cancelCheck();
    this.netRevision = 0;
    this.checkingStart = false;
    this.providerPending = false;
    clearTimeout(this.reloadRetry);
    this.waitingReload = '';
    this.awaitingBlock = false;
    this.ownerChallenge = '';
    this.adoption = '';
    this.cardStart = undefined;
    this.preparing = false;
    this.recoveredStartup = false;
    this.guard = false;
    this.activationGuard = false;
    this.queued = '';
    this.queuedGuard = false;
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
