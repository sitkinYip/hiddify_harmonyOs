import { Want } from '@kit.AbilityKit';
import { process, util } from '@kit.ArkTS';
import { clearVpnLive, markVpnLive } from './VpnLiveness';
import { BusinessError, commonEventManager, systemDateTime } from '@kit.BasicServicesKit';
import { VpnExtensionAbility, vpnExtension } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import core from 'libhiddify.so';
import { AUTO_NODE, CHAIN_ERRORS, ProfileStore, SessionProfile } from '../profiles/ProfileStore';
import { AppSettings, effectiveSettings, loadSettings, sourcePolicyIssue } from '../settings/SettingsStore';
import { excludedRoutes } from '../settings/TunnelOptions';
import { TunnelStats } from './HttpsProbe';
import { SessionNodes } from './NodeCommands';
import { NetworkWatch } from './NetworkWatch';
import { RouteStall } from './RouteStall';
import { GoMemory, VpnMemory } from './VpnMemory';
import { ruleApplications, SourceRules } from './SourceRules';
import { OwnerWatch } from './VpnOwner';
import { COMMAND, Signal, STATUS, TUN_ADDRESS, TUN_ADDRESS6, VPN_DNS, listen, notify, unlisten, validVpnId,
  vpnWant } from './VpnChannel';

interface ProviderStatus {
  code: number;
  provider?: string;
  deepSearch?: boolean;
}

interface LoginReply {
  vpn?: LoginFailure[];
}

interface LoginFailure {
  key: string;
  profile?: string;
  protocol: string;
  missing?: boolean;
  fingerprint?: string;
  changed?: boolean;
}

interface CoreStats extends TunnelStats, GoMemory {
  stopped?: number;
  failures: number;
  lookups: number;
  bootstrap: number;
  bootstrapFailed: number;
  lastError: number;
  natFound?: number;
  natBind?: number;
  natBindFail?: number;
  natSyn?: number;
  natWrite?: number;
  natAck?: number;
  natBack?: number;
  natRst?: number;
  dnsReq?: number;
  dnsReply?: number;
}

function defaultRoute(address: string, family: number): vpnExtension.RouteInfo {
  return {
    interface: 'vpn-tun',
    destination: { address: { address: address, family: family }, prefixLength: 0 },
    // On API 26, "::" as a next hop advertises a route without installing
    // it in the kernel. A directly attached IPv6 route needs an empty gateway.
    gateway: { address: family === 1 ? '0.0.0.0' : '', family: family },
    hasGateway: false,
    isDefaultRoute: true
  };
}

function networkConfig(settings: AppSettings, bundle: string): vpnExtension.VpnConfig {
  // Capture both families even when IPv6 is disabled in Go. Leaving ::/0
  // off the TUN gives the physical interface an unfiltered exit.
  const config: vpnExtension.VpnConfig = {
    addresses: [
      { address: { address: TUN_ADDRESS, family: 1 }, prefixLength: 30 },
      { address: { address: TUN_ADDRESS6, family: 2 }, prefixLength: 64 }
    ],
    routes: [defaultRoute('0.0.0.0', 1), defaultRoute('::', 2)].concat(excludedRoutes(settings)),
    dnsAddresses: [VPN_DNS],
    isIPv4Accepted: true,
    isIPv6Accepted: true,
    isBlocking: true,
    mtu: settings.mtu
  };
  if (settings.appMode !== 'all') {
    const apps = settings.apps.filter((name: string) => name.length > 0 && name !== bundle);
    if (apps.length === 0 || apps.length > 256) {
      throw new Error('Empty or invalid application list');
    }
    // The independent UI process must always be able to verify the tunnel.
    if (settings.appMode === 'include' && apps.length < 256) {
      config.trustedApplications = apps.concat(bundle);
    } else if (settings.appMode === 'exclude') {
      config.blockedApplications = apps;
    } else {
      throw new Error('Invalid application policy');
    }
  }
  return config;
}

function coreFailure(result: number): string {
  switch (result) {
    case 26:
      return '链式代理配置无效，请重新选择节点';
    case 27:
      return '两跳不能使用同一节点，请更换主节点';
    case 28:
      return '请在链式代理设置中确认服务商授权';
    case 29:
      return '服务商暂不支持当前操作';
    case 31:
      return '没有符合地区限制的节点，请调整自动选择地区或手选节点';
    case 13:
      return '配置中没有可用的代理节点';
    case 14:
    case 17:
      return '所选节点已失效，请重新选择';
    case 15:
      return '无法生成连接配置，请检查订阅';
    case 16:
      return '无法访问应用工作目录';
    case 18:
      return '配置过大，无法启动';
    default:
      return `Go 核心启动失败（${result}）`;
  }
}

export default class HiddifyVpnAbility extends VpnExtensionAbility {
  private lastLogin: string = '';
  private checkLogin: boolean = false;
  private bundle: string = '';
  private session: string = '';
  private ownerPid: number = 0;
  private challenge: string = '';
  private retryOwner: number = -1;
  private owner: OwnerWatch = new OwnerWatch();
  private statusNotification: boolean = false;
  private holdNotification: boolean = false;
  private verified: boolean = false;
  private autoStart: boolean = false;
  private routeKey: string = '';
  private providerStage: string = '';
  private providerChoice: string = '';
  private retryAnyRegion: boolean = false;
  private wakeProvider?: () => void;
  private nodes?: SessionNodes;
  private memory: VpnMemory = new VpnMemory();
  private network: NetworkWatch = new NetworkWatch((online: boolean, reason: number) => this.uplink(online, reason));
  private stall: RouteStall = new RouteStall();
  private netRevision: number = 0;
  private reportedOffline: boolean = false;
  private ipv6: boolean = true;
  private systemDns: boolean = false;
  private visible: boolean = true;
  private ownerLost: boolean = false;
  private destroyed: boolean = false;
  private sampleTimer: number = -1;
  private hasReply: boolean = false;
  private kernelSamples: number = 0;
  private lastError: number = 0;
  private phase: Signal = Signal.Awaiting;
  private subscriber?: commonEventManager.CommonEventSubscriber;
  private connection?: vpnExtension.VpnConnection;
  private fd: number = -1;
  private sourceRules: SourceRules = new SourceRules();
  private guard: boolean = false;
  private expectGuard: boolean = false;
  private allowLan: boolean = false;
  private blockedReason: string = '';
  private blocking: boolean = false;
  private pendingReload: string = '';
  private reloadMarker: string = '';
  private pendingMarker: string = '';
  private tunnelConfig: string = '';
  private reloading: boolean = false;
  private watching: boolean = false;
  private baseUp: number = 0;
  private baseDown: number = 0;
  private totalUp: number = 0;
  private totalDown: number = 0;
  private created: boolean = false;
  private coreInvoked: boolean = false;
  private loadedProfile: string = '';
  private profileRevision: number = 0;
  private recoveryMember: number = 0;
  private recoveryRegion: string = '';
  private recoveryRevision: number = 0;
  private deadline: number = -1;
  private pending: Promise<void> = Promise.resolve();

  onCreate(want: Want): void {
    this.bundle = this.context.applicationInfo.name;
    const id = want.parameters?.['session'];
    const pid = want.parameters?.['owner'];
    // First-time authorization can re-create the Want without parameters.
    // A partial Want must still match every original field that survived.
    if ((id !== undefined && (typeof id !== 'string' || !validVpnId(id))) ||
      (pid !== undefined && (typeof pid !== 'number' || !Number.isInteger(pid) || pid <= 0))) {
      this.ownerLost = true;
      this.close();
      return;
    }
    this.session = typeof id === 'string' ? id : '';
    this.ownerPid = typeof pid === 'number' ? pid : 0;
    this.expectGuard = want.parameters?.['expectGuard'] === true;
    const member = want.parameters?.['autoMember'];
    const revision = want.parameters?.['profileRevision'];
    if (this.session && this.ownerPid && typeof member === 'number' && Number.isInteger(member) &&
      typeof revision === 'number' && Number.isSafeInteger(revision)) {
      this.recoveryMember = member;
      this.recoveryRevision = revision;
      const cc = want.parameters?.['autoCountry'];
      if (typeof cc === 'number' && Number.isInteger(cc) && cc > 0 && cc <= 0xffff) {
        this.recoveryRegion = String.fromCharCode(cc >> 8, cc & 255);
      }
    }
    if (!this.session || !this.ownerPid) {
      this.challenge = util.generateRandomUUID();
    }
    this.memory.start(this.context.getApplicationContext(), this.context.filesDir);
    this.pending = this.subscribe();
  }

  onDestroy(): void {
    this.destroyed = true;
    this.close();
  }

  private async subscribe(): Promise<void> {
    try {
      this.subscriber = await listen(this.bundle, COMMAND, (message) => this.command(message));
      if (this.phase === Signal.Awaiting) {
        // An authorization dialog may return after the user cancels in the UI.
        // Never acquire a TUN until the original session confirms it is still active.
        this.deadline = setTimeout(() => {
          this.ownerLost = true;
          this.close('启动请求已过期，请重试');
        }, 10000);
        // Both Awaiting and Activate travel over a best-effort event
        // channel, including when the original Want is complete.
        this.requestOwner();
      }
    } catch {
      this.ownerLost = true;
      this.close('无法接收连接指令，请重试');
    }
  }

  private requestOwner(): void {
    if (this.phase !== Signal.Awaiting) {
      return;
    }
    if (this.session && this.ownerPid) {
      this.report();
    } else {
      notify(this.bundle, STATUS, this.challenge, Signal.RequestOwner);
    }
    this.retryOwner = setTimeout(() => this.requestOwner(), 700);
  }

  private confirmOwner(message: commonEventManager.CommonEventData): void {
    const value = message.parameters?.['detail'] as string | undefined;
    if (this.phase !== Signal.Awaiting || !this.challenge || message.data !== this.challenge ||
      typeof value !== 'string' || value.length > 47) {
      return;
    }
    const parts = value.split(':');
    if (parts.length !== 2 || !validVpnId(parts[0]) || !/^[1-9][0-9]{0,9}$/.test(parts[1])) {
      return;
    }
    const pid = Number(parts[1]);
    if ((this.session && this.session !== parts[0]) || (this.ownerPid && this.ownerPid !== pid)) {
      return;
    }
    this.session = parts[0];
    this.ownerPid = pid;
    // The reply supplies identity only. Activation needs a second, live
    // confirmation after the UI has seen the bound session.
    this.report();
  }

  private command(message: commonEventManager.CommonEventData): void {
    if (!this.session || !this.ownerPid) {
      if (message.code === Signal.ConfirmOwner) {
        this.confirmOwner(message);
      }
      return;
    }
    if (message.code === Signal.RulesUpdated) {
      if (this.phase === Signal.Ready && this.verified) {
        this.reload(false);
      } else if (this.phase === Signal.Starting || this.phase === Signal.Ready) {
        this.queueReload(false);
      }
      return;
    }
    if (message.code === Signal.Query) {
      // Only a freshly attached page queries without an existing session ID.
      if (message.data && message.data !== this.session) {
        return;
      }
      const marker = message.parameters?.['marker'] as string;
      if (message.data && marker && validVpnId(marker)) {
        notify(this.bundle, STATUS, this.session, Signal.PeerAck, marker);
      }
      this.updateVisibility(message.parameters?.['detail'] !== 'hidden');
      this.report('', !message.data && marker && validVpnId(marker) ? marker : '');
      this.reportNetwork();
      return;
    }
    if (message.code === Signal.OwnerExit && message.data === this.ownerPid.toString()) {
      this.ownerExited();
      return;
    }
    if (message.data !== this.session) {
      return;
    }
    if (message.code === Signal.Stop || message.code === Signal.Fault) {
      const fault = message.code === Signal.Fault;
      // A rejected login can fail the first HTTPS check before the 800 ms
      // sample. Never delay protection, owner teardown or an explicit stop.
      if ((fault || message.parameters?.['detail'] === 'checkLogin') && this.checkLogin && !this.lastLogin &&
        !this.verified && this.visible && this.phase === Signal.Ready) {
        const last = this.checkLogins(true);
        if (!this.guard) {
          this.pending = this.pending.then(() => last);
        }
      }
      this.close(fault ? '隧道未通过连通性检查' : '');
    } else if (message.code === Signal.ProviderChoice && this.phase === Signal.Starting &&
      this.providerStage.startsWith('offer:') && !this.providerChoice) {
      const reply = String(message.parameters?.['detail'] ?? '').split(':');
      if (reply.length === 2 && this.providerStage === 'offer:' + reply[0] &&
        ['deep', 'cancel', 'any'].includes(reply[1])) {
        this.providerChoice = reply[1];
        this.wakeProvider?.();
      }
    } else if (message.code === Signal.Reload) {
      const marker = message.parameters?.['marker'] as string;
      if (marker && validVpnId(marker) && marker !== this.reloadMarker && marker !== this.pendingMarker) {
        this.expectGuard = this.expectGuard || message.parameters?.['expectGuard'] === true;
        this.reload(message.parameters?.['detail'] === 'replace', marker);
      }
    } else if (message.code === Signal.Verified && this.phase === Signal.Ready) {
      this.verified = true;
      if (this.pendingReload) {
        const replace = this.pendingReload === 'replace';
        this.pendingReload = '';
        this.reload(replace);
      }
    } else if (message.code === Signal.Visibility) {
      this.updateVisibility(message.parameters?.['detail'] === 'visible');
      if (this.visible && this.providerStage.startsWith('offer:')) {
        this.report();
      }
    } else if (message.code === Signal.NodeRequest && this.phase === Signal.Ready) {
      this.nodes?.execute(this.bundle, this.session, message.parameters?.['detail'] as string);
    } else if (message.code === Signal.CheckReply && this.phase === Signal.Ready) {
      this.checkReply(Number(message.parameters?.['detail']));
    } else if (message.code === Signal.Activate && this.phase === Signal.Awaiting) {
      if (this.challenge && message.parameters?.['detail'] !== this.challenge) {
        return;
      }
      // The authorization UI can recreate the Want without parameters.
      // Accept the fallback only after validating this session's challenge.
      this.expectGuard = this.expectGuard || message.parameters?.['expectGuard'] === true;
      clearTimeout(this.retryOwner);
      this.challenge = '';
      clearTimeout(this.deadline);
      this.phase = Signal.Starting;
      this.report();
      this.pending = this.open();
    }
  }

  private updateVisibility(visible: boolean): void {
    if (this.visible !== visible) {
      this.memory.interruptIdle();
      this.visible = visible;
    }
  }

  private reportNetwork(changed: boolean = false): void {
    // Keep an outage that starts and ends while the UI is hidden, without
    // waking it for background queries or online-to-online route changes.
    const offline = this.netRevision < 0;
    if (!this.watching || this.netRevision === 0 || (!changed && this.phase !== Signal.Ready) ||
      (!this.visible && (!changed || offline === this.reportedOffline))) {
      return;
    }
    this.reportedOffline = offline;
    notify(this.bundle, STATUS, this.session, Signal.Network, this.netRevision.toString());
  }

  private async recheckPath(reason: number): Promise<void> {
    this.memory.interruptIdle();
    try {
      hilog.info(0, 'Hiddify', 'Path check reason=%{public}d', reason);
      const task: Promise<string> = core.command(JSON.stringify({ op: 'network', index: reason }));
      await task;
    } catch {
      hilog.warn(0, 'Hiddify', 'Uplink refresh failed');
    }
  }

  private async uplink(online: boolean, reason: number): Promise<void> {
    // The watcher outlives a reload or a guard. Keep its revision current
    // even when the core cannot accept a network command yet.
    if (!this.watching) {
      return;
    }
    this.stall.reset();
    this.memory.interruptIdle();
    const next = Math.abs(this.netRevision) + 1;
    this.netRevision = online ? next : -next;
    if (online && this.phase === Signal.Ready) {
      await this.recheckPath(reason);
    } else if (!online) {
      hilog.info(0, 'Hiddify', 'Uplink offline');
    }
    if (Math.abs(this.netRevision) === next) {
      this.reportNetwork(true);
    }
  }

  private async checkReply(port: number): Promise<void> {
    if (!Number.isInteger(port) || port <= 0 || port > 65535) {
      return;
    }
    let confirmed = false;
    try {
      const task: Promise<number> = core.hasReply(port);
      confirmed = (await task) === 1;
    } catch {
      hilog.warn(0, 'Hiddify', 'VPN check unavailable');
    }
    if (this.phase === Signal.Ready) {
      notify(this.bundle, STATUS, this.session, Signal.Reply, (confirmed ? port : -port).toString());
    }
  }

  private ownerExited(): void {
    this.ownerLost = true;
    this.close();
  }

  private progress(stage: string): void {
    if (this.providerStage !== stage && this.phase === Signal.Starting) {
      this.providerStage = stage;
      this.report();
    }
  }

  // Provider initialization can outlive the regular TUN startup timeout.
  // Never publish Ready or make the HTTPS probe until the provider is up.
  private async waitForProvider(allowOffer: boolean): Promise<boolean> {
    let asked = !allowOffer;
    let settling = 0;
    this.providerChoice = '';
    this.retryAnyRegion = false;
    this.deadline = setTimeout(() => this.close('连接链式代理服务超时，请重试'), 190000);
    try {
      while (this.phase === Signal.Starting) {
        const request: Promise<string> = core.command('{"op":"status","index":-1}');
        const status = JSON.parse(await request) as ProviderStatus;
        if (this.phase !== Signal.Starting) {
          return false;
        }
        if (status.code !== 0 || !status.provider) {
          this.close('链式代理服务未能建立连接');
          return false;
        }
        // A saved region change must win even if the former provider
        // recovers in the same poll that receives the user's answer.
        if (this.providerStage.startsWith('offer:') && this.providerChoice === 'any') {
          this.retryAnyRegion = true;
          return false;
        }
        if (status.provider === 'ready') {
          this.providerStage = '';
          return true;
        }
        if (this.providerStage.startsWith('offer:')) {
          if (this.providerChoice === 'cancel') {
            this.close('未找到可用的链式代理服务器');
            return false;
          }
          if (this.providerChoice === 'deep') {
            this.progress('searching');
            const retry: Promise<string> = core.command('{"op":"providerSearch","index":-1}');
            if ((JSON.parse(await retry) as ProviderStatus).code !== 0) {
              this.close('无法开始深度搜索，请重新连接');
              return false;
            }
            if (this.phase !== Signal.Starting) {
              return false;
            }
            // Only an explicit retry grants another startup window.
            clearTimeout(this.deadline);
            this.deadline = setTimeout(() => this.close('深度搜索超时，请重试'), 190000);
            settling = 3;
          }
        } else if (!asked && status.deepSearch === true) {
          asked = true;
          this.progress('offer:' + util.generateRandomUUID());
        } else if (status.provider === 'failed') {
          if (settling-- <= 0) {
            this.close('链式代理服务未能建立连接');
            return false;
          }
        } else if (!['registering', 'searching', 'connecting'].includes(status.provider)) {
          this.close('无法确认链式代理服务状态');
          return false;
        } else {
          settling = 0;
          this.progress(status.provider);
        }
        await new Promise<void>((resolve) => {
          const timer = setTimeout(() => resolve(), 1000);
          this.wakeProvider = (): void => {
            clearTimeout(timer);
            resolve();
          };
        });
        this.wakeProvider = undefined;
      }
    } catch {
      this.close('无法确认链式代理服务状态');
    } finally {
      clearTimeout(this.deadline);
    }
    return false;
  }

  private queueReload(replace: boolean): void {
    // A background rule update may start between the UI's verification and
    // its next command. Never downgrade a queued profile replacement.
    this.pendingReload = replace || this.pendingReload === 'replace' ? 'replace' : 'policy';
  }

  private reload(replace: boolean, marker: string = ''): void {
    if (this.phase === Signal.Starting) {
      if (marker) {
        this.pendingMarker = marker;
      }
      this.queueReload(replace);
      return;
    }
    if (this.phase !== Signal.Ready && this.phase !== Signal.Blocked) {
      return;
    }
    this.reloadMarker = marker;
    this.memory.interruptIdle();
    const rebuild = replace || this.phase === Signal.Blocked;
    this.reloading = true;
    this.phase = Signal.Starting;
    this.verified = false;
    this.providerStage = '';
    this.blockedReason = '';
    this.nodes?.close();
    this.nodes = undefined;
    clearTimeout(this.sampleTimer);
    this.report();
    this.pending = this.pending.then(() => this.open(rebuild));
  }

  private async acquire(config: vpnExtension.VpnConfig): Promise<void> {
    let connection: vpnExtension.VpnConnection;
    try {
      connection = vpnExtension.createVpnConnection(this.context);
    } catch (reason) {
      throw reason as Error;
    }
    this.connection = connection;
    await connection.protectProcessNet();
    if (this.phase !== Signal.Starting) {
      return;
    }
    try {
      this.fd = await connection.create(config);
    } catch (reason) {
      throw reason as Error;
    }
    this.created = true;
    this.tunnelConfig = JSON.stringify(config);
    this.reportGuard();
  }

  private async stopEngine(): Promise<number> {
    this.sourceRules.detach();
    if (!this.coreInvoked) {
      return 0;
    }
    const task: Promise<number> = core.stop();
    const result = await task;
    this.coreInvoked = false;
    this.baseUp = this.totalUp;
    this.baseDown = this.totalDown;
    hilog.info(0, 'Hiddify', 'Core stop=%{public}d', result);
    return result;
  }

  // A locked or busy database is not an empty profile list. Retry reads
  // only, without starting another tunnel or refreshing the subscription.
  private async readActive(store: ProfileStore): Promise<SessionProfile | undefined> {
    for (let attempt = 0; attempt < 3; attempt++) {
      if (this.phase !== Signal.Starting) {
        return undefined;
      }
      try {
        return await store.active();
      } catch (error) {
        const message = (error as Error)?.message;
        if (message === '请先添加订阅') {
          throw new Error('请先添加订阅');
        }
        const locked = message === '无法打开配置库，请解锁设备后重试';
        if (attempt === 2 || (!locked && message !== '无法读取当前配置')) {
          throw new Error(locked ? '配置库暂时不可用，请解锁设备后重试' : '暂时无法读取当前配置，请重试');
        }
        hilog.warn(0, 'Hiddify', 'Profile read retry=%{public}d open=%{public}d', attempt + 1, locked ? 1 : 0);
        await new Promise<void>((resolve) => setTimeout(resolve, attempt === 0 ? 250 : 750));
      }
    }
    return undefined;
  }

  private async open(rebuild: boolean = true, retrying: boolean = false): Promise<void> {
    let step = '检查应用进程';
    try {
      const monitored = retrying || this.reloading ||
        await this.owner.start(this.context.filesDir, this.session, this.ownerPid, () => this.ownerExited());
      if (this.phase !== Signal.Starting) {
        return;
      }
      if (!monitored) {
        this.close('无法监测应用进程，请重新打开应用');
        return;
      }
      step = '读取设置';
      let missingSettings = false;
      const settings = effectiveSettings(await loadSettings(this.context, (): void => { missingSettings = true; }));
      // A missing row must not silently reset an existing protection policy.
      // An explicit change in a valid settings row is still honored.
      if (missingSettings && (this.guard || this.expectGuard)) {
        throw new Error('Missing protection settings');
      }
      // A rules-only read can still be in flight when an authenticated
      // replacement arrives. Its row cannot consume the queued request.
      if (!this.pendingMarker) {
        this.expectGuard = false;
      }
      if (this.phase !== Signal.Starting) {
        return;
      }
      if (settings.serviceMode === 'proxy') {
        this.close('已切换到代理模式，请重新连接');
        return;
      }
      const sourceIssue = sourcePolicyIssue(settings);
      if (sourceIssue) {
        this.close(sourceIssue, true);
        return;
      }
      const config = networkConfig(settings, this.bundle);
      this.guard = !!settings.killSwitch;
      this.reportGuard();
      this.allowLan = settings.killSwitchAllowLan !== false;
      if (this.created && this.tunnelConfig !== JSON.stringify(config)) {
        this.close('VPN 网卡设置已变更，请重新连接');
        return;
      }
      // Take both default routes before loading a protected profile. The
      // extension owns the original descriptor even if parsing/start fails.
      if (this.guard && !this.created) {
        step = '创建虚拟网卡';
        await this.acquire(config);
        if (this.phase !== Signal.Starting) {
          return;
        }
      }
      step = '读取配置';
      const store = new ProfileStore(this.context);
      const profile = await this.readActive(store);
      if (!profile || this.phase !== Signal.Starting) {
        return;
      }
      step = '读取链式代理';
      this.autoStart = profile.selected === AUTO_NODE;
      settings.bestIndex = profile.bestIndex ?? -1;
      this.ipv6 = settings.ipv6;
      this.systemDns = settings.dns === 'local';
      const resume = this.autoStart && (settings.preferSameRegion || settings.autoRegions?.length) && this.recoveryRevision > 0 &&
        profile.updatedAt === this.recoveryRevision ? this.recoveryMember - 1 : -1;
      this.recoveryRevision = 0;
      const options = await store.nativeSettings(profile, settings, this.coreInvoked ? this.loadedProfile : '', resume,
        this.recoveryRegion);
      this.routeKey = await store.measurementKey(settings);
      const provider = (settings.chainStatus === 'off' && !!profile.hints?.enabled.includes('chain')) ||
        (!!settings.chainStatus && settings.chainStatus !== 'off' && !!settings.chainMode && settings.chainMode !== 'profile');
      if (this.phase !== Signal.Starting) {
        return;
      }
      this.statusNotification = settings.notify;
      this.holdNotification = this.guard && settings.killSwitchHold !== false;
      step = '创建虚拟网卡';
      if (!this.created) {
        await this.acquire(config);
      }
      if (this.phase !== Signal.Starting) {
        return;
      }
      // Go duplicates the borrowed descriptor. The original belongs to VpnConnection.
      step = '启动 Go 核心';
      if (provider) {
        this.progress('connecting');
      }
      let result = 30;
      const names = ruleApplications(settings.rules);
      if (names.length && profile.serverless) {
        this.close('按来源应用分流需要代理节点');
        return;
      }
      if (!rebuild && !names.length && this.coreInvoked && !provider) {
        const request: Promise<string> = core.command(JSON.stringify({ op: 'reload', settings: options }));
        result = (JSON.parse(await request) as ProviderStatus).code;
        hilog.info(0, 'Hiddify', 'Core hot reload=%{public}d', result);
      }
      if (result === 30 && this.phase === Signal.Starting) {
        step = '核对来源应用';
        const entries = names.length ? await this.sourceRules.prepare(this.context.filesDir, names) : [];
        if (this.phase !== Signal.Starting) {
          return;
        }
        if (names.length && !entries.length) {
          this.close('来源应用无法核对，请重新同步或关闭相关规则', true);
          return;
        }
        step = '启动 Go 核心';
        if (await this.stopEngine() !== 0) {
          this.close('无法重载核心，请重试');
          return;
        }
        if (this.phase !== Signal.Starting) {
          return;
        }
        if (names.length) {
          step = '核对来源应用';
          if (!this.sourceRules.attach(entries)) {
            this.close('来源应用无法核对，请重新同步或关闭相关规则', true);
            return;
          }
          step = '启动 Go 核心';
        }
        this.kernelSamples = settings.tunImplementation === 'mixed' || settings.tunImplementation === 'system' ? 5 : 0;
        this.coreInvoked = true;
        const task: Promise<number> = core.connectWithOptions(this.fd, profile.content, profile.selected,
          this.context.filesDir, options);
        result = await task;
        hilog.info(0, 'Hiddify', 'Core start=%{public}d', result);
      }
      if (this.phase !== Signal.Starting) {
        return;
      }
      if (result !== 0) {
        const unverified = (settings.tunImplementation ?? 'gvisor') !== 'gvisor';
        this.close(unverified && (result === 5 || result === 6) ?
          `核心启动失败（${result}），请在「入站」切回 gVisor 重试` : coreFailure(result));
        return;
      }
      if (provider && (!await this.waitForProvider(!retrying && settings.chainStatus === 'unblocker') ||
        this.phase !== Signal.Starting)) {
        if (this.retryAnyRegion && !retrying && this.phase === Signal.Starting &&
          settings.chainMode === 'psiphon' && settings.chainStatus === 'unblocker' && settings.psiphonRegion) {
          // The UI persisted a new region. Keep this exact TUN and owner.
          this.progress('connecting');
          await this.open(true, true);
        } else if (this.retryAnyRegion && this.phase === Signal.Starting) {
          this.close('无法切换地区，请重新连接');
        }
        return;
      }
      this.loadedProfile = profile.id + '/' + profile.updatedAt;
      this.profileRevision = profile.updatedAt ?? 0;
      this.nodes = new SessionNodes(store, profile, () => this.close('节点切换未能保存，请重新连接'));
      this.lastLogin = '';
      this.checkLogin = !!profile.hasVpnLogin;
      markVpnLive(this.context.filesDir, this.session, process.pid);
      this.stall.reset();
      this.phase = Signal.Ready;
      if (!this.watching) {
        this.network.start();
        this.watching = true;
      }
      this.reloading = false;
      // A user reload can race a rules-only rebuild. Finish the requested
      // generation before asking the controller to validate the new path.
      if (this.pendingMarker && this.pendingReload) {
        const marker = this.pendingMarker;
        const replace = this.pendingReload === 'replace';
        this.pendingMarker = '';
        this.pendingReload = '';
        this.reload(replace, marker);
        return;
      }
      this.report();
      this.sampleTimer = setTimeout(() => this.sample(), 800);
    } catch (err) {
      if (step === '核对来源应用') {
        this.close('来源应用无法核对，请重新同步或关闭相关规则', true);
        return;
      }
      if (step === '读取配置') {
        const message = (err as Error)?.message;
        this.close(message === '请先添加订阅' || message === '配置库暂时不可用，请解锁设备后重试' ?
          message : '暂时无法读取当前配置，请重试');
        return;
      }
      if (step === '读取设置') {
        this.close('暂时无法读取连接设置，请重试', true);
        return;
      }
      if (step === '读取链式代理') {
        const message = (err as Error).message;
        this.close(CHAIN_ERRORS.includes(message) ? message : '链式代理节点已失效，请重新选择');
        return;
      }
      const code = (err as BusinessError).code;
      hilog.error(0, 'Hiddify', 'VPN stage=%{public}s code=%{public}d', step, code ?? -1);
      this.close(code === 2203002 ? '已有 VPN 连接，请先断开' : `${step}失败（${code ?? 0}）`);
    }
  }

  private async checkLogins(finalCheck: boolean = false): Promise<void> {
    const activeNodes = this.nodes;
    let timer = -1;
    try {
      const task: Promise<string> = core.command('{"op":"vpnNeeds"}');
      const result = finalCheck ? await Promise.race([task, new Promise<string>((resolve) => {
        timer = setTimeout(() => resolve('{}'), 200);
      })]) : await task;
      const report = JSON.parse(result) as LoginReply;
      const stale = finalCheck ? this.phase !== (this.guard ? Signal.Blocked : Signal.Closing) :
        this.phase !== Signal.Ready || this.nodes !== activeNodes;
      if (!activeNodes || stale || !this.visible || this.ownerLost || this.destroyed) {
        return;
      }
      if (!report.vpn?.length) {
        this.lastLogin = '';
        return;
      }
      // Only fixed-format identifiers and the new SHA-256 pin cross IPC.
      const detail = JSON.stringify(report.vpn, ['key', 'profile', 'protocol', 'missing', 'changed', 'fingerprint']);
      if (detail !== this.lastLogin && detail.length < 6400) {
        notify(this.bundle, STATUS, this.session, Signal.VpnLogin, detail);
        this.lastLogin = detail;
      }
    } catch {
      // A stale or closing session will be sampled again only if still ready.
    } finally {
      clearTimeout(timer);
    }
  }

  private async sample(): Promise<void> {
    // A reload keeps the VPN session and TUN but replaces SessionNodes.
    // An outstanding stats call belongs only to the core that issued it.
    const activeNodes = this.nodes;
    if (!activeNodes || this.phase !== Signal.Ready) {
      return;
    }
    try {
      const task: Promise<string> = core.stats();
      const data = await task;
      if (this.nodes !== activeNodes || this.phase !== Signal.Ready) {
        return;
      }
      const counters = JSON.parse(data) as CoreStats;
      this.memory.sample(counters);
      // Limited to early kernel-stack samples. Never log a tuple, route,
      // node, application name, UID or network identifier.
      if (this.kernelSamples > 0) {
        this.kernelSamples--;
        hilog.info(0, 'Hiddify', 'TUN nat found=%{public}d bind=%{public}d fail=%{public}d syn=%{public}d ' +
          'write=%{public}d ack=%{public}d back=%{public}d rst=%{public}d dns=%{public}d reply=%{public}d',
          counters.natFound ?? 0, counters.natBind ?? 0, counters.natBindFail ?? 0,
          counters.natSyn ?? 0, counters.natWrite ?? 0, counters.natAck ?? 0, counters.natBack ?? 0,
          counters.natRst ?? 0, counters.dnsReq ?? 0, counters.dnsReply ?? 0);
      }
      if (counters.stopped === 1) {
        this.close('核心已停止接收流量，请重试');
        return;
      }
      // Whitelist counters before crossing the process boundary.
      const stats: TunnelStats = { up: this.baseUp + counters.up, down: this.baseDown + counters.down,
        answered: counters.answered };
      if (counters.autoMember && this.profileRevision > 0) {
        stats.autoMember = counters.autoMember;
        stats.autoCountry = counters.autoCountry;
        stats.profileRevision = this.profileRevision;
      }
      if (!Number.isFinite(stats.up) || !Number.isFinite(stats.down) || !Number.isFinite(stats.answered)) {
        return;
      }
      this.totalUp = stats.up;
      this.totalDown = stats.down;
      // A stalled path can keep the same network ID. Do not signal a
      // handoff to the UI or open a second VPN for this check.
      if (this.netRevision >= 0 && this.stall.sample(systemDateTime.getUptime(systemDateTime.TimeType.STARTUP),
        stats.answered, counters.failures, counters.lastError)) {
        this.recheckPath(5);
      } else if (!this.visible && this.verified && this.netRevision >= 0) {
        this.memory.background(stats.up, stats.down, stats.answered, counters.failures);
      }
      if (!this.hasReply && stats.answered > 0) {
        this.hasReply = true;
        hilog.info(0, 'Hiddify', 'Proxy TCP reply confirmed');
      } else if (!this.hasReply && counters.lastError > 0 && this.lastError !== counters.lastError) {
        this.lastError = counters.lastError;
        hilog.info(0, 'Hiddify', 'VPN diag failures=%{public}d dns=%{public}d bootstrapFailed=%{public}d err=%{public}d',
          counters.failures, counters.lookups, counters.bootstrapFailed, counters.lastError);
      }
      // The owning UIAbility updates the system task and desktop cards even
      // while its window is in the background. Only pass numeric counters.
      notify(this.bundle, STATUS, this.session, Signal.Stats, JSON.stringify(stats));
      if (this.visible) {
        if (this.checkLogin) {
          await this.checkLogins();
        }
      }
    } catch {
      hilog.warn(0, 'Hiddify', 'VPN counters unavailable');
    } finally {
      if (this.phase === Signal.Ready && this.nodes === activeNodes) {
        this.sampleTimer = setTimeout(() => this.sample(), 1800);
      }
    }
  }

  private reportGuard(discovery: string = ''): void {
    if (this.created && this.guard) {
      notify(this.bundle, STATUS, this.session, Signal.Guarding, '', discovery);
    }
  }

  private report(detail: string = '', discovery: string = ''): void {
    if (this.blocking && this.phase === Signal.Blocked) {
      // A native operation can still hold the borrowed fd. Acknowledge the
      // heartbeat without advertising a fully installed guard until it ends.
      this.reportGuard(discovery);
      return;
    }
    let value = detail;
    if (this.phase === Signal.Awaiting) {
      value = this.challenge;
    } else if (this.phase === Signal.Ready) {
      value = (this.ipv6 ? 'dual' : 'v4') + ':' + this.routeKey + (this.guard ? ':guard' : ':') +
        (this.systemDns ? ':local' : ':') + (this.statusNotification ? ':notify' : '') +
        (this.holdNotification && this.statusNotification ? ':hold' : '');
    } else if (this.phase === Signal.Blocked) {
      value = this.blockedReason;
    } else if (this.phase === Signal.Starting) {
      value = this.providerStage;
    }
    // A replacement page can distinguish a recovering tunnel from a fresh start.
    let status = this.phase;
    if (this.reloading && status === Signal.Starting) {
      status = Signal.Reloading;
    }
    if (this.phase === Signal.Ready) {
      if (this.verified) {
        status = Signal.Verified;
      } else if (this.autoStart) {
        status = Signal.AutoReady;
      }
    }
    notify(this.bundle, STATUS, this.session, status, value, discovery || this.reloadMarker);
    if (this.phase === Signal.Starting) {
      // A recreated UI missed acquire(). It must request a fault, not a
      // disconnect, if the in-flight operation exceeds its deadline.
      this.reportGuard();
    }
  }

  private async block(): Promise<void> {
    try {
      await this.stopEngine();
      if (this.phase !== Signal.Blocked) {
        return;
      }
      this.coreInvoked = true;
      const task: Promise<number> = core.connectWithOptions(this.fd, '#guard', '#guard', this.context.filesDir,
        this.allowLan ? '#hdy-block-lan#' : '#hdy-block#');
      const result = await task;
      hilog.info(0, 'Hiddify', 'VPN guard=%{public}d', result);
      if (result !== 0) {
        throw new Error('guard');
      }
    } catch {
      // Keeping the original descriptor open still captures both families.
      this.blockedReason = '核心不可用，局域网例外已暂停';
    } finally {
      this.blocking = false;
      if (this.phase === Signal.Blocked) {
        this.report();
      }
    }
  }

  private close(detail: string = '', protectReload: boolean = false): void {
    this.memory.interruptIdle();
    if (this.phase === Signal.Closing || this.phase === Signal.Closed) {
      return;
    }
    clearTimeout(this.retryOwner);
    clearTimeout(this.deadline);
    clearTimeout(this.sampleTimer);
    this.wakeProvider?.();
    this.wakeProvider = undefined;
    this.nodes?.close();
    this.nodes = undefined;
    // Never release an existing TUN into direct mode because a local
    // package binding expired during a settings reload. A deliberate stop
    // or owner exit still releases the tunnel even in this state.
    if (detail && (this.guard || (protectReload && this.reloading)) && this.created &&
      !this.ownerLost && !this.destroyed) {
      if (this.phase !== Signal.Blocked) {
        this.phase = Signal.Blocked;
        // A retry always rebuilds from the latest saved profile and options.
        this.pendingReload = '';
        this.pendingMarker = '';
        this.blockedReason = detail;
        this.verified = false;
        this.blocking = true;
        this.pending = this.pending.then(() => this.block());
      }
      return;
    }
    this.memory.stop();
    clearVpnLive(this.context.filesDir, this.session);
    this.watching = false;
    this.network.stop();
    this.phase = Signal.Closing;
    this.report();
    this.release(detail);
  }

  private async release(detail: string): Promise<void> {
    // Do not close a descriptor while its asynchronous create/start is still pending.
    await this.pending;
    this.owner.close();
    unlisten(this.subscriber);
    this.subscriber = undefined;
    if (this.coreInvoked) {
      try {
        const result = await this.stopEngine();
        if (result !== 0) {
          detail = detail || `Go 核心停止失败（${result}）`;
        }
      } catch {
        detail = detail || 'Go 核心停止失败';
      }
    }
    if (this.connection && this.created) {
      try {
        await this.connection.destroy();
      } catch {
        detail = detail || '虚拟网卡释放失败，请检查系统 VPN 设置';
      }
    }
    this.connection = undefined;
    this.phase = Signal.Closed;
    // Revocation and owner exit during teardown cancel pending login retries.
    this.report(this.destroyed || this.ownerLost ? '' : detail);
    if (this.ownerLost && !this.destroyed) {
      try {
        await vpnExtension.stopVpnExtensionAbility(vpnWant(this.bundle, this.session));
      } catch {
        hilog.warn(0, 'Hiddify', 'Owner exited after tunnel teardown');
      }
    }
  }
}
