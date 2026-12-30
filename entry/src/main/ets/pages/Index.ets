import { bundleManager, common, ConfigurationConstant } from '@kit.AbilityKit';
import { vibrator } from '@kit.SensorServiceKit';
import { NodeCatalog } from '../profiles/ProfileStore';
import { tunnelRouteKey } from '../settings/TunnelOptions';
import { HdyLog } from '../components/HdyLog';
import { appKind, exitDetails, ExitRecord, exitTitle, LogReply, SessionEvent } from '../profiles/Journal';
import { uiMaterial } from '@kit.ArkUI';
import { nodeMaterial, USE_FLAT_PANELS } from '../components/Material';
import { pasteError, profileText } from '../profiles/ProfilePaste';
import { BusinessError } from '@kit.BasicServicesKit';
import core from 'libhiddify.so';
import { HdyConnectionButton } from '../components/HdyConnectionButton';
import { HdyNodes, NodesController } from '../components/HdyNodes';
import { emptyHop, HdyChainNodes, HopView } from '../components/HdyChainNodes';
import { HdyRuleGroup } from '../settings/RuleGroupsEditor';
import { parseProxyExpression, routeFilters } from '../settings/RouteModel';
import { KeepTop } from '../profiles/KeepTop';
import { HdyLeakTest } from '../components/HdyLeakTest';
import { HdyConnections } from '../components/HdyConnections';
import { HdyNodeInfo } from '../components/HdyNodeInfo';
import { HdyHealth } from '../components/HdyHealth';
import { activeMember, eligibleDelays, failedChecks, FlagInfo, flagFor, InfoReply, rememberFlag, statusDelay } from '../profiles/NodeDiagnostics';
import { HdyHomeNode } from '../components/HdyHomeNode';
import { nodeLabel } from '../components/NodeRegion';
import { HdyProfileCard, displaySize } from '../components/HdyProfileCard';
import { requestNotice } from '../notifications/TunnelNotice';
import { AppSettings, autoModeLabel, databaseName, defaultSettings, loadSettings, saveSettings, SETTINGS_UNAVAILABLE,
  startSeparateStores, hasOldStores, removeOldStores, SubscriptionIdentity,
  AUTO_MODES, MODE_LABELS, copySettings, hasCustomInterval, defaultCheckInterval, needsTransferConsent,
  transferBudget, validateSettings, validateChainSelection } from '../settings/SettingsStore';
import { SettingsPage } from '../settings/SettingsPage';
import { registerPreferences } from '../settings/UserPreferences';
import { parentSection } from '../settings/SettingsNavigation';
import { setRegionalDns } from '../settings/SettingsStore';
import { matchesAutoRegions } from '../settings/AutoRegions';
import { HdyWelcome } from '../settings/HdyWelcome';
import { CARD_ACTIONS } from '../switchform/SystemActions';
import { MotionPreference, localizedMode, useEnglish } from '../settings/Experience';
import { Channel, installedChannel, queryRelease } from '../settings/Distribution';
import { checkDue } from '../settings/ReleaseInfo';
import { copyProviderHops, providerValues } from '../settings/ProviderOptions';
import { scheduledAppLists } from '../settings/AppRecommendations';
import { suggestionsDue } from '../settings/AppRouting';
import { discardRules, ensureRules } from '../settings/RuleFiles';
import { RuleSet } from '../settings/SettingsStore';
import { RuleSchedule } from '../settings/RuleSchedule';
import { NodeSession, NodeView, idleView } from '../profiles/NodeSession';
import { SpeedPlan } from '../profiles/SpeedPlan';
import { ProfileDetailsController, HdyProfileDetails } from '../components/HdyProfileDetails';
import { editorJson } from '../profiles/EditorImport';
import { HdyImportOptions } from '../components/HdyImportOptions';
import { actionLabel } from '../components/HdyActions';
import { CHECK_MS, isDue, isStale, MAX_INTERVAL_HOURS } from '../profiles/ProfileSchedule';
import { consumeIncoming, normalizeProfileLink, pickProfiles, ProfileInput, wrappedSubscription,
  scanProfile } from '../profiles/ProfileInputs';
import { displayProfiles, needsRestart, refreshBatch, savedRow, UpdateRow, updateSummary } from '../profiles/ProfileManagement';
import { importLabel, nodeReport, profileChallenge, profileFailure, skippedNodes } from '../profiles/ProfileReport';
import { AUTO_NODE, bestNode, LoginPrompt, ProfileAuth, ProfileStore, VpnHint, VpnProfile } from '../profiles/ProfileStore';
import { HdyVpnLogin } from '../components/HdyVpnLogin';
import { ProfileFilter } from '../profiles/ProfileFilter';
import { profileSource, SubscriptionJob } from '../profiles/Subscription';
import { FreeEntry } from '../profiles/FreeProfiles';
import { clearExpiredShares } from '../profiles/ProfileOutput';
import { subscriptionOrigin } from '../profiles/ProfileOverrides';
import { VpnController, VpnState } from '../vpn/VpnController';
import { takeSystemAction } from '../switchform/SystemActions';
import { desktopSession } from '../switchform/DesktopSession';
import { cardExtras } from '../switchform/SwitchCards';

enum HdyPanel {
  Add,
  Profiles,
  Details,
  Updates,
  Nodes,
  Info,
  Health,
  Logs,
  Quick
}

enum HdyCoreState {
  Loading,
  Ready,
  Failed
}

registerPreferences();

@Entry
@Component
struct Index {
  @StorageLink('hdyLanguage') private language: string = 'system';
  @StorageLink('hdyIntroDone') private introDone: boolean = false;
  @State private welcoming: boolean = false;
  @State private motion: boolean = false;
  private motionPreference: MotionPreference = new MotionPreference();
  private channel: Channel = Channel.Unconfigured;
  private checkingVersion: boolean = false;
  @StorageProp('hdyTop') private insetTop: number = 0;
  @StorageProp('hdyBottom') private insetBottom: number = 0;
  @StorageProp('hdyKeyboard') private keyboard: number = 0;
  @State private vpnPrompt: LoginPrompt | undefined = undefined;
  @State private allowSeparateStores: boolean = false;
  @State private storesReady: boolean = false;
  @State private oldStores: boolean = false;
  @State private loginBusy: boolean = false;
  private loginRequested: boolean = false;
  private pendingLogin?: VpnHint[];
  private pendingLoginSession: string = '';
  private promptSession: string = '';
  private loginAfterSheet: boolean = false;
  private readingLogin: boolean = false;
  @StorageProp('hdyLeft') private insetLeft: number = 0;
  @StorageProp('hdyRight') private insetRight: number = 0;
  @StorageProp('hdyDark') private darkMode: boolean = false;

  @StorageProp('hdyVisible') @Watch('pageVisibility') private visible: boolean = true;
  @StorageProp('hdySystemAction') @Watch('handleSystemAction') private systemAction: number = 0;
  private lastSystemToggle: number = 0;
  @State private config: AppSettings = defaultSettings();
  @State private section: string = '';
  @State private quickSection: string = '';
  @State private cardView: string = '';
  @State private editingCard: string = '';
  @State private routeLink: string = '';
  @State private nodeView: NodeView = idleView();
  @State private events: SessionEvent[] = [];
  @State private incidentVersion: number = 0;
  private eventId: number = 0;
  private logCapacity: number = 1000;
  @State private catalog: NodeCatalog = { types: [], warnings: [] };
  private catalogTicket: number = 0;
  @State private hopCatalog: NodeCatalog = { types: [], warnings: [] };
  @State private flags: FlagInfo[] = [];
  private flagScope: string = '';
  private flagEpoch: number = 0;
  @State private observedExit: string = '';
  private observedMember: number = -1;
  @State private infoIndex: number = -1;
  @State private infoSecondary: boolean = false;
  private hopController: NodesController = new NodesController();
  private fromList: boolean = false;
  private lastHop: AppSettings | undefined;
  @State private switching: number = -2;
  @State private nodeGroup: string = '';
  @State private hopState: HopView = emptyHop();
  @State private hopBusy: boolean = false;
  private hopRequest: number = 0;
  private pollingHop: boolean = false;
  @State private tab: number = 0;
  @State private connections: boolean = false;
  @State private leakTest: boolean = false;
  @State private networkPage: boolean = false;
  private nodesController: NodesController = new NodesController();
  @State private panel: HdyPanel = HdyPanel.Add;
  @State private sheetVisible: boolean = false;
  @State private profiles: VpnProfile[] = [];
  @State private inputText: string = '';
  @State private inputOrigin: string = '';
  @State private inputName: string = '';
  @State private needsUnlock: boolean = false;
  @State private unlockPassword: string = '';
  @State private unlockRefresh: string = '';
  @State private saving: boolean = false;
  @State private pasting: boolean = false;
  private pasteTicket: number = 0;
  @State private refreshingId: string = '';
  @State private issue: string = '';
  @State private versionName: string = '';
  @State private coreStatus: HdyCoreState = HdyCoreState.Loading;
  @State private vpnStatus: VpnState = VpnState.Idle;
  @State private vpnDetail: string = '';
  @State private upBytes: number = 0;
  @State private downBytes: number = 0;
  @State private upLight: number = 0;
  @State private downLight: number = 0;

  private store?: ProfileStore;
  private session?: NodeSession;
  private writing: boolean = false;
  private attached: boolean = false;
  private active: boolean = false;
  private ruleSchedule: RuleSchedule = new RuleSchedule((): void => this.rulesUpdated());
  @StorageProp('hdyIncoming') @Watch('incoming') private incomingSerial: number = 0;
  @StorageLink('hdyProfileOrder') private order: string = 'newest';
  @State private picking: boolean = false;
  @State private manual: boolean = false;
  @State private creatingNode: boolean = false;
  @State private freeExpanded: boolean = false;
  private freeChoice?: FreeEntry;
  @State private period: number = 0;
  @State private hours: string = '24';
  private periodChanged: boolean = false;
  private download?: SubscriptionJob;
  @State private requestStatus: string = '';
  @State private canCancel: boolean = false;
  @State private showBatch: boolean = false;
  @State private batchStopped: boolean = false;
  @State private authRequired: boolean = false;
  @State private username: string = '';
  @State private password: string = '';
  @State private files: ProfileInput[] = [];
  private subscriptionLink: boolean = false;
  @State private importRows: UpdateRow[] = [];
  private retryFiles: Map<string, ProfileInput> = new Map();
  @State private authRow: string = '';
  @State private pruning: boolean = false;
  @State private pruneIds: string[] = [];
  private downloadNotice: string = '';
  @State private detailId: string = '';
  @State private shareFirst: boolean = false;
  @State private shareTag: string = '';
  @State private editLocalFirst: boolean = false;
  @State private outcomeId: string = '';
  @State private outcome: number = 0;
  @State private batchRows: UpdateRow[] = [];
  @State private batchRunning: boolean = false;
  private detailsController: ProfileDetailsController = new ProfileDetailsController();
  private receiving: boolean = false;
  private pendingInputs: ProfileInput[] = [];
  private unchanged: string[] = [];
  private flashTimer: number = -1;
  private updateTimer: number = -1;
  private checkingApps: boolean = false;
  private nextAppAttempt: number = 0;
  private previousTime: number = 0;
  private readonly nodeSurface: uiMaterial.Material | undefined = nodeMaterial();
  private controller: VpnController = desktopSession.controller;
  private connectionChanged = (state: VpnState, detail: string): void => {
    if (state !== VpnState.Failed && state !== VpnState.Unconfirmed &&
      (state !== this.vpnStatus || state === VpnState.Connected)) {
      this.record(this.eventMessage(state, detail), state === VpnState.Connected && !!detail && !detail.includes('正在验证'));
    }
    if (state === VpnState.Connected && this.vpnStatus === VpnState.Reloading && !detail) {
      this.toast('已应用到当前连接');
    } else if (state !== this.vpnStatus && this.visible && (this.tab === 1 || this.sheetVisible)) {
      if (state === VpnState.Blocked) {
        this.toast('连接失败，断网保护已拦截流量');
      } else if (state === VpnState.Failed || state === VpnState.Unconfirmed) {
        this.toast(detail || '连接失败，请返回首页重试');
      }
    }
    const networkCheck = state === VpnState.Connected &&
      (detail === '正在验证网络连接' || detail === '网络已断开，等待恢复');
    // A settings reload keeps the TUN. Only the same live session, profile
    // revisions, chain and uplink may use the previous exit observations.
    if (networkCheck || (state !== VpnState.Connected && state !== VpnState.Reloading) ||
      (this.flags.length > 0 && (!this.flagScope || this.flagScope !== this.exitScope()))) {
      this.forgetExits();
    }
    if (state !== VpnState.Connected || networkCheck) {
      this.observedExit = '';
      if (networkCheck && this.panel === HdyPanel.Info && this.sheetVisible) {
        this.sheetVisible = false;
      }
    }
    this.vpnStatus = state;
    if (state !== VpnState.Connected) {
      this.hopRequest++;
      this.hopState = emptyHop();
    }
    this.session?.connect(state === VpnState.Connected);
    this.syncDesktop();
    this.vpnDetail = detail;
  };

  private exitScope(): string {
    const session = this.controller.settingsSession();
    const main = this.profiles[0];
    if (!session || !main) {
      return '';
    }
    const hop = this.config.chainStatus !== 'off' && this.config.chainProfileId ?
      this.profiles.find((item: VpnProfile): boolean => item.id === this.config.chainProfileId) : undefined;
    return session + '/' + this.controller.networkRevision() + '/' + main.id + '/' + main.updatedAt +
      '/' + (hop?.id ?? '') + '/' + (hop?.updatedAt ?? 0) + '/' + this.flagEpoch;
  }

  private forgetExits(): void {
    this.flagEpoch++;
    this.flagScope = '';
    this.flags = [];
    this.observedExit = '';
  }

  private trafficChanged = (up: number, down: number): void => {
    const now = Date.now();
    const seconds = this.previousTime > 0 ? Math.max(1, (now - this.previousTime) / 1000) : 2;
    this.upLight = this.light((up - this.upBytes) / seconds);
    this.downLight = this.light((down - this.downBytes) / seconds);
    this.previousTime = up + down === 0 ? 0 : now;
    this.upBytes = up;
    this.downBytes = down;
    if (this.config.chainGroup && this.visible) {
      this.updateHop();
    }
  };

  private syncDesktop(): void {
    const profile = this.profiles[0];
    const exit = this.isHopExit() ? this.hopProfile() : undefined;
    const delay = exit ? (this.hopState.delays?.[this.hopState.active] ?? 0) : this.homeDelay();
    const feedback = profile && this.outcomeId === profile.id ? (this.outcome > 0 ? 'ok' : 'failed') :
      (profile && this.refreshingId === profile.id ? 'busy' : '');
    desktopSession.setProfile(profile, this.config.serviceMode === 'proxy' && !this.config.killSwitch,
      profile && !profile.protectedConfig ? this.activeLabel() : '',
      cardExtras(this.config, profile, exit, exit ? this.hopName() : '', delay, feedback));
  }

  private eventMessage(state: VpnState, detail: string): string {
    if (this.config.serviceMode === 'proxy') {
      switch (state) {
        case VpnState.Starting: return '正在启动代理';
        case VpnState.Connected: return '代理端口已开启';
        case VpnState.Stopping: return '正在关闭代理';
        case VpnState.Reloading: return '正在应用代理设置';
        case VpnState.Failed: return '代理启动失败';
        default: return '代理已关闭';
      }
    }
    if (state === VpnState.Connected) {
      if (!detail) {
        return '隧道 HTTPS 验证通过';
      }
      if (detail.includes('正在验证')) {
        return '正在验证网络连接';
      }
      if (detail === 'IPv6 暂时不可用' || detail === 'IPv4 暂时不可用') {
        return detail;
      }
      return detail.includes('断开') ? '等待网络恢复' : '隧道未通过连通性检查';
    }
    switch (state) {
      case VpnState.Starting: return '正在启动 VPN';
      case VpnState.Reloading: return '正在应用连接设置';
      case VpnState.Blocked: return '断网保护已拦截流量';
      case VpnState.Unconfirmed: return '无法确认 VPN 状态';
      case VpnState.Stopping: return '正在关闭 VPN';
      case VpnState.Failed: return 'VPN 连接失败';
      default: return 'VPN 已断开';
    }
  }

  private record(text: string, warning: boolean = false, boot: boolean = false): void {
    const event: SessionEvent = {
      id: ++this.eventId, at: Date.now() * 1000, source: boot ? 4 : 1,
      message: text, level: warning ? (text.includes('失败') ? 4 : 3) : 2, kind: appKind(text)
    };
    this.events = [event].concat(this.events.slice(0, this.logCapacity - 1));
  }

  private async openJournal(): Promise<void> {
    try {
      const last = AppStorage.get<ExitRecord>('hdyLastExit');
      AppStorage.setOrCreate<ExitRecord>('hdyLastExit', { previous: 0 });
      const task: Promise<string> = core.command(JSON.stringify({
        op: 'logOpen', dir: this.inputContext().filesDir, index: last?.previous ?? 0, settings: JSON.stringify(last)
      }));
      const result = JSON.parse(await task) as LogReply;
      if (!this.active || !result.journal) {
        return;
      }
      this.logCapacity = result.journal.settings.capacity;
      if (last?.previousAt && last.previousAt * 1000 > result.journal.settings.since) {
        this.controller.incidents.open(this.inputContext().filesDir);
        this.controller.incidents.mainExit(last);
      }
      // Launch metadata is historical. Recording it now would create a false live incident.
      const details = exitDetails(result.journal.settings);
      if (details && result.journal.prompt && this.visible && !this.sheetVisible) {
        this.getUIContext().showAlertDialog({
          title: exitTitle(result.journal.settings.previous), message: details,
          primaryButton: { value: '关闭', action: (): void => {} },
          secondaryButton: { value: '查看日志', action: (): void => this.showPanel(HdyPanel.Logs) }
        });
      }
    } catch {
      this.record('诊断记录暂不可用', true, true);
    }
  }

  private feedback(): void {
    if (this.config.haptics) {
      try {
        vibrator.startVibration({ type: 'time', duration: 12 }, { usage: 'touch' }).catch((): void => {});
      } catch {
        // Vibration may be disabled or unsupported.
      }
    }
  }

  aboutToAppear(): void {
    clearExpiredShares(this.inputContext());
    this.motionPreference.start((value: boolean): void => { this.motion = value; }, this.visible);
    desktopSession.onChange = this.connectionChanged;
    desktopSession.onStats = this.trafficChanged;
    desktopSession.beforeCard = async (op: string): Promise<boolean> => {
      if (!this.active || this.writing || this.switching !== -2 || this.saving ||
        this.coreStatus !== HdyCoreState.Ready || this.vpnPrompt) {
        return false;
      }
      if (op === 'connect') {
        await this.session?.cancelOffline();
      }
      return this.active;
    };
    this.controller.onProviderOffer = (token: string): void => this.offerDeepSearch(token);
    this.controller.onVpnLogin = (raw: string, session: string): void => this.failedLogin(raw, session);
    this.controller.proxyMode = (): boolean => this.config.serviceMode === 'proxy' && !this.config.killSwitch;
    this.controller.protectionRequested = (): boolean => !!this.config.killSwitch;
    this.active = true;
    try {
      this.channel = installedChannel(this.inputContext());
      this.versionName = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT).versionName;
    } catch {
      this.versionName = '';
    }
    this.openJournal();
    this.prepare();
  }

  aboutToDisappear(): void {
    this.download?.cancel();
    this.motionPreference.stop();
    this.controller.onProviderOffer = undefined;
    this.controller.incidents.onRecord = undefined;
    this.controller.onVpnLogin = undefined;
    this.controller.proxyMode = undefined;
    this.controller.protectionRequested = undefined;
    this.pendingLogin = undefined;
    this.pendingLoginSession = '';
    this.promptSession = '';
    this.vpnPrompt = undefined;
    this.active = false;
    this.ruleSchedule.stop();
    clearTimeout(this.updateTimer);
    clearTimeout(this.flashTimer);
    this.pendingInputs = [];
    this.session?.display(false, false);
    this.session?.cancelOffline();
    desktopSession.unbind();
    this.attached = false;
    this.clearDraft();
  }

  onBackPress(): boolean {
    if (this.vpnPrompt) {
      this.cancelLogin();
      return true;
    }
    if (this.sheetVisible && this.panel === HdyPanel.Nodes && (this.nodeGroup === 'hop' ? this.hopController : this.nodesController).back()) {
      return true;
    }
    if (!this.sheetVisible && this.leakTest) {
      this.closeTest();
      return true;
    }
    if (!this.sheetVisible && this.connections) {
      this.connections = false;
      return true;
    }
    if (!this.sheetVisible && this.tab === 1) {
      if (this.section) {
        this.section = parentSection(this.section);
      } else {
        this.tab = 0;
      }
      return true;
    }
    return false;
  }

  private closeTest(): void {
    if (this.networkPage) {
      this.networkPage = false;
    } else {
      this.leakTest = false;
    }
  }

  private light(bytesPerSecond: number): number {
    return Math.min(1, Math.log10(1 + Math.max(0, bytesPerSecond) / 100) / 3);
  }

  private async prepare(): Promise<void> {
    this.coreStatus = HdyCoreState.Loading;
    this.storesReady = false;
    this.allowSeparateStores = false;
    this.vpnDetail = '';
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (!this.attached) {
        await desktopSession.attach(context);
        if (!this.active) {
          return;
        }
        this.attached = true;
        const history = this.controller.incidents;
        this.incidentVersion++;
        history.onRecord = (): void => { this.incidentVersion++; };
      }
      // Resolve the settings namespace first. A failed startup must not
      // cache an old profile or catalog handle before the recovery choice.
      let noPreferences = false;
      this.config = await loadSettings(context, (): void => { noPreferences = true; });
      this.store = new ProfileStore(context);
      this.theme(this.config.theme);
      this.session = new NodeSession(context, this.store, this.controller, (view: NodeView, selected: string): void => {
        if (this.active) {
          if (this.nodeView.testing && !view.testing && view.freshDelays?.length) {
            const count = eligibleDelays(view.freshDelays, view.sleeping, view.excluded)
              .filter((ms: number): boolean => ms > 0).length;
            this.record('可用节点 ' + count + ' / ' + view.freshDelays.length);
          }
          if (view.active >= 0 && this.nodeView.active !== view.active && selected === AUTO_NODE) {
            this.record('自动选择已更新');
          }
          if (this.checksFailed(view) && !this.checksFailed(this.nodeView)) {
            this.controller.incidents.checksFailed();
          }
          this.nodeView = view;
          const current = this.profiles[0];
          if (current && selected && current.selected !== selected) {
            current.selected = selected;
            this.profiles = this.profiles.slice();
          }
          if (this.observedExit && this.homeMember() !== this.observedMember) {
            this.observedExit = '';
          }
          this.syncDesktop();
        }
      }, (message: string): void => this.notifyFailure(message));
      this.session.connect(this.vpnStatus === VpnState.Connected);
      await this.reloadProfiles();
      this.storesReady = true;
      this.oldStores = await hasOldStores(context).catch((): boolean => false);
      // Never infer a fresh install from an absent preference alone. The
      // settings row, profiles and any legacy database take precedence.
      this.welcoming = !this.introDone && noPreferences && !this.oldStores && this.profiles.length === 0;
      if (!this.welcoming) {
        this.introDone = true;
      }
    } catch (reason) {
      const inaccessible = (reason as Error)?.message === SETTINGS_UNAVAILABLE;
      this.vpnDetail = inaccessible ? SETTINGS_UNAVAILABLE : '无法加载配置或 VPN 状态，请重试';
      if (inaccessible) {
        try {
          this.allowSeparateStores = (await databaseName(this.inputContext(), 'settings.db')) === 'settings.db';
        } catch {
          this.allowSeparateStores = false;
        }
      }
      this.coreStatus = HdyCoreState.Failed;
      return;
    }
    try {
      this.coreStatus = (await core.check()) === 42 ? HdyCoreState.Ready : HdyCoreState.Failed;
    } catch {
      this.coreStatus = HdyCoreState.Failed;
    }
    this.record(this.coreStatus === HdyCoreState.Ready ? 'Hiddify Core 自检通过' : '核心自检失败',
      this.coreStatus === HdyCoreState.Failed, true);
    this.handleSystemAction();
    this.incoming();
    this.scheduleUpdates(1500);
    this.checkVersion();
    if (this.active && this.coreStatus === HdyCoreState.Ready) {
      this.ruleSchedule.configure(this.inputContext(), this.config, this.visible);
    }
  }

  private confirmSeparateStores(): void {
    this.getUIContext().showAlertDialog({
      title: '另建加密库？',
      message: '原库会保留。订阅和应用清单需重新导入，设置和规则库恢复默认。若设备刚刚锁定，请先解锁再重试。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '另建加密库', action: async (): Promise<void> => {
        if (!this.active || !this.allowSeparateStores || this.vpnStatus !== VpnState.Idle) {
          return;
        }
        this.allowSeparateStores = false;
        this.coreStatus = HdyCoreState.Loading;
        try {
          await startSeparateStores(this.inputContext());
          await this.prepare();
        } catch {
          this.coreStatus = HdyCoreState.Failed;
          this.vpnDetail = '无法另建加密库，请重试';
        }
      } }
    });
  }

  private confirmRemoveOldStores(): void {
    this.getUIContext().showAlertDialog({
      title: '删除旧加密库？',
      message: '旧库中的订阅、设置、规则库记录和应用清单将永久删除。当前使用的新库不受影响。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '删除旧库', fontColor: $r('app.color.ui_error'), action: async (): Promise<void> => {
        if (!this.active || !this.storesReady || !this.oldStores || this.saving || this.vpnStatus !== VpnState.Idle) {
          return;
        }
        this.saving = true;
        try {
          await removeOldStores(this.inputContext());
          this.oldStores = false;
          this.toast('已删除旧库');
        } catch {
          this.toast('旧库未完全删除，请重试');
        } finally {
          this.saving = false;
        }
      } }
    });
  }

  private async reloadProfiles(): Promise<void> {
    if (this.store) {
      this.profiles = await this.store.list();
      await this.pruneRuleChoices();
      this.loadCatalog();
      await this.session?.reset(this.profiles[0]);
      this.syncDesktop();
    }
  }

  // Profiles and settings live in separate encrypted stores. Remove names
  // belonging to deleted subscriptions, retrying at startup after interruption.
  // The active profile's projection is unchanged, so no VPN reload is needed.
  private async pruneRuleChoices(): Promise<void> {
    const choices = this.config.ruleChoices;
    if (!this.active || this.writing || !choices?.length) {
      return;
    }
    const ids = new Set<string>(this.profiles.map(profile => profile.id));
    const retained = choices.filter(choice => ids.has(choice.profile));
    if (retained.length === choices.length) {
      return;
    }
    this.writing = true;
    try {
      const next = copySettings(this.config);
      next.ruleChoices = retained;
      await saveSettings(this.inputContext(), next);
      this.config = next;
    } catch {
      this.record('已删除订阅的节点组选择将在下次启动时清理', true);
    } finally {
      this.writing = false;
    }
  }

  private openCardView(id: string, view: string): void {
    if (this.sheetVisible || this.vpnPrompt || this.saving || this.writing || this.loginBusy ||
      (this.section && this.section !== 'cards' && this.section !== 'general' && this.section !== 'about')) {
      this.toast(this.text('请先完成当前操作', 'Finish the current task first'));
      return;
    }
    this.connections = false;
    this.leakTest = false;
    this.networkPage = false;
    if (view === 'customize') {
      this.editingCard = id;
      this.openSetting('cards');
      return;
    }
    this.tab = 0;
    this.section = '';
    if (view === 'profiles') {
      this.showPanel(HdyPanel.Profiles);
    } else if (view === 'nodes') {
      this.homeNodeAction(false);
    } else if (view === 'update') {
      const profile = this.profiles[0];
      if (!profile?.remote) {
        this.showPanel(HdyPanel.Profiles);
        return;
      }
      this.getUIContext().showAlertDialog({
        title: this.text('更新当前订阅？', 'Update current subscription?'),
        message: this.vpnStatus === VpnState.Connected ?
          this.text('节点变更后将重新连接。', 'Changes to proxies will reconnect the tunnel.') : '',
        primaryButton: { value: this.text('取消', 'Cancel'), action: (): void => {} },
        secondaryButton: { value: this.text('更新', 'Update'), action: (): void => {
          if (this.active && this.visible && this.profiles[0]?.id === profile.id && this.profiles[0]?.remote) {
            this.refreshProfile(profile.id);
          }
        } }
      });
    } else if (CARD_ACTIONS.includes(view)) {
      this.showPanel(HdyPanel.Quick);
      this.cardView = view;
    }
  }

  private handleSystemAction(): void {
    if (this.welcoming || !this.visible || !this.active || this.coreStatus === HdyCoreState.Loading) {
      return;
    }
    const request = takeSystemAction((session: string): boolean => this.controller.noticeMatches(session));
    if (!request || (request.op === 'toggle' && this.lastSystemToggle > 0 &&
      request.time - this.lastSystemToggle < 900)) {
      return;
    }
    if (request.op === 'cardView') {
      this.openCardView(request.card ?? '', request.view ?? '');
      return;
    }
    this.lastSystemToggle = request.op === 'toggle' ? request.time : 0;
    // Reveal the connection state on a warm launch, including idempotent
    // commands. Leave any open editor and its unsaved draft intact.
    if (!this.sheetVisible && !this.vpnPrompt && !this.writing) {
      if (['proxyLocal', 'proxyLan', 'about'].includes(this.section)) {
        this.section = '';
      }
      this.tab = 0;
      this.connections = false;
      this.leakTest = false;
      this.networkPage = false;
    }
    const idle = this.vpnStatus === VpnState.Idle || this.vpnStatus === VpnState.Failed;
    if ((request.op === 'connect' && !idle) || (request.op === 'disconnect' && idle)) {
      return;
    }
    if (this.shouldHold()) {
      this.toast('请在首页长按连接按钮，断开并解除保护');
      return;
    }
    if (idle && this.sheetVisible) {
      this.toast('请先关闭当前窗口，再连接');
      return;
    }
    if (this.writing || this.switching !== -2 || (this.saving && this.vpnStatus !== VpnState.Connected) ||
      this.vpnStatus === VpnState.Stopping ||
      (request.op === 'toggle' && (this.vpnStatus === VpnState.Starting || this.vpnStatus === VpnState.Reloading))) {
      this.toast('正在切换连接，请稍后重试');
      return;
    }
    this.toggleVpn();
  }

  private pageVisibility(): void {
    this.motionPreference.display(this.visible);
    this.checkVersion();
    this.handleSystemAction();
    if (this.visible && this.pendingLogin) {
      this.loginIfNeeded(false);
    }
    this.incoming();
    this.scheduleUpdates(1500);
    if (this.active && this.coreStatus === HdyCoreState.Ready) {
      this.ruleSchedule.configure(this.inputContext(), this.config, this.visible);
    }
    this.session?.display(this.visible, this.sheetVisible && this.panel === HdyPanel.Nodes);
  }

  private async finishWelcome(region: string, language: string): Promise<boolean> {
    if (!this.welcoming || this.profiles.length || !this.active || !this.storesReady) {
      return false;
    }
    const next = copySettings(this.config);
    next.routeRegion = region;
    setRegionalDns(next, region);
    if (!await this.persistSettings(next)) {
      return false;
    }
    this.language = language;
    this.introDone = true;
    this.welcoming = false;
    this.handleSystemAction();
    this.incoming();
    return true;
  }

  private async checkVersion(): Promise<void> {
    if (this.channel !== Channel.Community || !this.active || !this.visible || this.welcoming ||
      !this.storesReady || !this.versionName ||
      this.checkingVersion || !checkDue(Date.now(), AppStorage.get<number>('hdyReleaseChecked') ?? 0,
      AppStorage.get<boolean>('hdyAutoUpdate') ?? false)) {
      return;
    }
    this.checkingVersion = true;
    const beta = AppStorage.get<boolean>('hdyBetaUpdate') ?? false;
    AppStorage.set<number>('hdyReleaseChecked', Date.now());
    try {
      const data = await queryRelease(this.channel, this.versionName, beta);
      if (!this.active || !AppStorage.get<boolean>('hdyAutoUpdate') ||
        beta !== AppStorage.get<boolean>('hdyBetaUpdate')) {
        return;
      }
      if (!data || data.tag === AppStorage.get<string>('hdyIgnoredRelease')) {
        AppStorage.setOrCreate<string>('hdyReleaseResult', '');
        return;
      }
      AppStorage.setOrCreate<string>('hdyReleaseResult', JSON.stringify(data));
      if (this.visible && !this.sheetVisible && !this.vpnPrompt && !this.section && !this.connections && !this.leakTest) {
        this.getUIContext().showAlertDialog({
          title: 'Hiddify ' + data.tag,
          message: this.text('鸿蒙版有新版本', 'A new HarmonyOS version is available.'),
          buttons: [
            { value: this.text('稍后', 'Later'), action: (): void => {} },
            { value: this.text('跳过此版本', 'Skip version'), action: (): void => {
              AppStorage.set<string>('hdyIgnoredRelease', data.tag);
              AppStorage.set<string>('hdyReleaseResult', '');
            } },
            { value: this.text('查看更新', 'View release'), action: (): void => this.openSetting('about') }
          ]
        });
      }
    } catch {
      // Automatic checks are best effort. The manual check shows failures.
    } finally {
      this.checkingVersion = false;
    }
  }

  private text(zh: string, en: string): string {
    return useEnglish(this.language) ? en : zh;
  }

  private theme(name: string): void {
    try {
      const mode = name === 'light' ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT :
        (name === 'dark' || name === 'black' ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK :
          ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
      this.getUIContext().getHostContext()?.getApplicationContext().setColorMode(mode);
    } catch {
      this.notifyFailure('无法应用外观设置');
    }
  }

  private async saveAutoMode(context: common.Context, value: AppSettings, identity?: SubscriptionIdentity,
    rebuild: boolean = false): Promise<void> {
    const profile = this.profiles[0];
    const store = this.store;
    if (!store || !profile) {
      throw new Error('当前配置已变更，请重新打开设置');
    }
    const session = this.controller.settingsSession();
    await this.session?.cancelOffline();
    const previous = profile.selected;
    if (previous !== AUTO_NODE) {
      await store.select(profile.id, AUTO_NODE, previous);
    }
    try {
      await saveSettings(context, value, identity);
    } catch (reason) {
      // Profile and settings live in different databases. Only undo our own selection.
      if (previous !== AUTO_NODE) {
        try {
          await store.select(profile.id, previous, AUTO_NODE);
        } catch {
          await this.reloadProfiles();
          throw new Error('策略未保存，请重新确认所选节点');
        }
      }
      throw reason as Error;
    }
    profile.selected = AUTO_NODE;
    this.profiles = this.profiles.slice();
    if (this.active && session && this.controller.settingsSession() === session) {
      this.record('自动选择策略已更改，正在重新连接');
      if (rebuild) {
        this.controller.restart(session, true);
      } else {
        // The persisted selection must be read back, even if a policy-only
        // core reload could otherwise be handled without replacing it.
        this.controller.reload(true);
      }
    }
  }

  private rulesUpdated(): void {
    if (this.active && this.vpnStatus !== VpnState.Blocked && this.vpnStatus !== VpnState.Unconfirmed) {
      this.controller.reload();
    }
  }

  private networkOptions(value: AppSettings): string {
    const exclude = ['theme', 'haptics', 'noticeSpeed', 'noticeNames', 'quickItems', 'userAgent', 'ruleUpdateHours', 'intervalCustom',
      'killSwitchHold', 'killSwitchInQuickSettings', 'appLists', 'hideLocalProxyOnPick', 'tunExcludeRanges'];
    const names = Object.keys(value).filter((key: string) => !exclude.includes(key)).sort();
    const fields = value as Object as Record<string, Object>;
    return JSON.stringify(names.map((key: string) => key + '=' + JSON.stringify(fields[key])));
  }

  private confirmRebuild(): Promise<boolean> {
    return new Promise<boolean>((resolve) => {
      this.getUIContext().showAlertDialog({
        title: '重建系统 VPN？',
        message: '更改网络路由、应用范围或 MTU 需要重建网卡。期间断网保护会短暂失效，流量可能直连。',
        primaryButton: { value: '取消', action: (): void => resolve(false) },
        secondaryButton: { value: '重建', action: (): void => resolve(true) },
        cancel: (): void => resolve(false)
      });
    });
  }

  private matchesRegions(profile: VpnProfile, settings: AppSettings, flags: FlagInfo[]): boolean {
    let regions = settings.autoRegions ?? [];
    if (!regions.length || profile.serverless) {
      return true;
    }
    const keep = profile.keepTop;
    if (keep?.countries.length) {
      // ChosenProxies takes precedence only if at least one tag still exists.
      const tags = new Set<string>(keep.tags);
      if (!tags.size || !profile.nodes.some((name: string): boolean => tags.has(name))) {
        regions = regions.filter((code: string): boolean => keep.countries.includes(code));
        if (!regions.length) {
          return false;
        }
      }
    }
    return matchesAutoRegions(profile.nodes, flags, regions, this.nodeView.excluded);
  }

  private async persistSettings(value: AppSettings, identity?: SubscriptionIdentity): Promise<boolean> {
    if (this.writing) {
      this.notifyFailure('正在保存设置，请稍后重试');
      return false;
    }
    const sessionId = this.controller.settingsSession();
    const switchingService = (value.serviceMode ?? 'tun') !== (this.config.serviceMode ?? 'tun');
    const rebuild = switchingService || tunnelRouteKey(value) !== tunnelRouteKey(this.config) ||
      value.mtu !== this.config.mtu || value.appMode !== this.config.appMode ||
      (value.appMode !== 'all' && JSON.stringify(value.apps) !== JSON.stringify(this.config.apps));
    const changed = rebuild || this.networkOptions(this.config) !== this.networkOptions(value);
    // Hot reload applies to new flows. Replace the engine without releasing
    // the TUN when tightening protection so old direct sockets cannot linger.
    const tighten = !!value.killSwitch && (!this.config.killSwitch ||
      (!!this.config.killSwitchCustomRouting && !value.killSwitchCustomRouting));
    if (changed && (this.switching !== -2 || this.saving || this.vpnStatus === VpnState.Starting ||
      this.vpnStatus === VpnState.Unconfirmed || (rebuild && this.vpnStatus === VpnState.Reloading))) {
      this.notifyFailure('请等待当前操作完成');
      return false;
    }
    const changeMode = this.profiles.length > 0 && ((this.config.autoMode ?? 'lowest') !== (value.autoMode ?? 'lowest') ||
      (value.autoMode === 'spread' && (this.config.balancerStrategy ?? '') !== (value.balancerStrategy ?? '')));
    const current = this.profiles[0];
    const hopChanged = this.config.chainStatus !== value.chainStatus || (value.chainStatus !== 'off' &&
      (this.config.chainGroup !== value.chainGroup || this.config.chainProfileId !== value.chainProfileId ||
        this.config.chainNode !== value.chainNode || this.config.chainMode !== value.chainMode ||
        this.config.psiphonRegion !== value.psiphonRegion ||
        JSON.stringify(this.config.providerHops) !== JSON.stringify(value.providerHops)));
    const regionChange = JSON.stringify(value.autoRegions ?? []) !== JSON.stringify(this.config.autoRegions ?? []);
    if (current && (changeMode || ((regionChange || hopChanged || rebuild) && current.selected === AUTO_NODE)) &&
      !this.matchesRegions(current, value, hopChanged || rebuild ? [] : this.flags)) {
      this.notifyFailure(this.text('没有符合地区限制的节点，请调整自动选择地区或手选节点',
        'No matching nodes. Change the regions or choose a node manually.'));
      return false;
    }
    if (changeMode) {
      if (!this.canChange()) {
        return false;
      }
      this.saving = true;
    }
    this.writing = true;
    try {
      if (rebuild && !switchingService && sessionId && (this.config.killSwitch || value.killSwitch) && !await this.confirmRebuild()) {
        return false;
      }
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (value.notify && !this.config.notify && !await requestNotice(context)) {
        this.notifyFailure('请在系统设置中允许 Hiddify 发送通知');
        return false;
      }
      await ensureRules(context, value);
      const expired = (this.config.ruleSets ?? []).filter((item: RuleSet): boolean =>
        !value.ruleSets?.some((next: RuleSet): boolean => next.file === item.file));
      if (changeMode) {
        await this.saveAutoMode(context, value, identity, rebuild);
      } else {
        await saveSettings(context, value, identity);
      }
      if (value.theme !== this.config.theme) {
        this.theme(value.theme);
      }
      const switchedOn = !this.config.haptics && value.haptics;
      this.config = value;
      if (hopChanged) {
        this.forgetExits();
        this.hopState = emptyHop();
        this.loadHopCatalog();
      }
      this.syncDesktop();
      if (this.active && sessionId && changed && !changeMode && this.controller.settingsSession() === sessionId) {
        if (this.vpnStatus === VpnState.Blocked && !value.killSwitch) {
          await this.controller.disconnect();
        } else if (rebuild) {
          this.controller.restart(sessionId, true);
        } else {
          this.controller.reload(tighten);
        }
      }
      this.ruleSchedule.configure(context, value, this.active && this.visible && this.coreStatus === HdyCoreState.Ready);
      try {
        await this.session?.settingsChanged(value);
      } catch {
        this.notifyFailure('设置已保存，测速结果将在下次打开时重置');
      }
      await discardRules(context, expired);
      if (switchedOn) {
        this.feedback();
      }
      return true;
    } catch (reason) {
      this.notifyFailure((reason as Error).message || '无法保存设置');
      return false;
    } finally {
      this.writing = false;
      if (changeMode) {
        this.saving = false;
        this.session?.display(this.visible, this.sheetVisible && this.panel === HdyPanel.Nodes);
      }
    }
  }

  private hopProfile(): VpnProfile | undefined {
    if (!this.config.chainGroup || this.config.chainStatus === 'off') {
      return undefined;
    }
    return this.profiles.find((p: VpnProfile): boolean =>
      p.id === this.config.chainProfileId && p.id !== this.profiles[0]?.id);
  }

  private hopName(): string {
    if (!this.config.chainGroup) {
      return this.config.chainNode ?? '';
    }
    const extra = this.hopProfile();
    if (!extra) {
      return '节点组不可用';
    }
    const index = this.hopState.active;
    if (this.vpnStatus === VpnState.Connected && index >= 0 && extra.nodes[index]) {
      return extra.nodes[index];
    }
    return this.config.chainNode === AUTO_NODE ? '自动选择' : (this.config.chainNode ?? '');
  }

  private async updateHop(): Promise<void> {
    const hop = this.hopProfile();
    if (!hop || !this.active || !this.visible || this.hopBusy || this.pollingHop ||
      this.vpnStatus !== VpnState.Connected) {
      return;
    }
    this.pollingHop = true;
    const version = this.hopRequest;
    try {
      const state = JSON.parse(await this.controller.nodeCommand('chainStatus', -1, String(hop.updatedAt))) as HopView;
      if (this.active && version === this.hopRequest && this.hopProfile()?.updatedAt === hop.updatedAt &&
        this.hopProfile()?.id === hop.id && state.code !== 23) {
        this.hopState = state;
        if (this.observedExit && this.homeMember() !== this.observedMember) {
          this.observedExit = '';
        }
        this.syncDesktop();
      }
    } catch {
      // The next foreground heartbeat requests a new snapshot.
    } finally {
      this.pollingHop = false;
    }
  }

  private async hopAction(op: string, index: number, plan?: SpeedPlan): Promise<void> {
    const hop = this.hopProfile();
    if (!hop || this.hopBusy || this.saving || this.writing || this.switching !== -2 || this.nodeView.testing ||
      index < -1 || index >= hop.nodes.length || !['chainSelect', 'chainTest', 'chainCancel', 'chainSpeed', 'chainClearSpeed'].includes(op)) {
      return;
    }
    const live = this.vpnStatus === VpnState.Connected;
    if (!live && (op !== 'chainSelect' || !this.canChange() || !!this.controller.settingsSession())) {
      this.notifyFailure('请等待 VPN 状态更新');
      return;
    }
    const session = this.controller.settingsSession();
    const original = this.config;
    const revision = String(hop.updatedAt);
    this.hopRequest++;
    this.hopBusy = true;
    this.writing = true;
    let changed = false;
    try {
      let result = emptyHop();
      if (live) {
        const detail = op === 'chainSpeed' ? revision + ':' + JSON.stringify(plan) : revision;
        result = JSON.parse(await this.controller.nodeCommand(op, index, detail)) as HopView;
        if (this.controller.settingsSession() !== session) {
          return;
        }
        if (result.code) {
          if (result.code === 24 && op === 'chainSelect') {
            this.controller.reload(true);
          }
          throw new Error(result.code === 27 ? '两跳不能使用相同节点' :
            result.code === 23 ? '请等待当前测速完成' : '节点组不可用，请检查第二份配置');
        }
        changed = op === 'chainSelect';
      }
      if (op === 'chainSelect') {
        if ((live && result.selected !== index) || this.config !== original ||
          this.hopProfile()?.updatedAt !== hop.updatedAt || this.hopProfile()?.id !== hop.id) {
          throw new Error('节点组已更新，请重新选择');
        }
        const next = copySettings(original);
        next.chainNode = index === -1 ? AUTO_NODE : hop.nodes[index];
        await saveSettings(this.inputContext(), next);
        changed = false;
        this.config = next;
        this.feedback();
        if (live && this.controller.settingsSession() === session) {
          this.forgetExits();
          this.controller.recheck();
        }
        this.session?.settingsChanged(next).catch((): void => {});
      }
      if (live && this.controller.settingsSession() === session) {
        this.hopState = result;
      }
    } catch (error) {
      if (changed && this.controller.settingsSession() === session) {
        try {
          const undo = JSON.parse(await this.controller.nodeCommand('chainRollback', -1, revision)) as HopView;
          if (undo.code) {
            this.controller.reload(true);
          }
        } catch {
          this.controller.reload(true);
        }
      }
      this.notifyFailure((error as Error).message || '节点切换失败');
    } finally {
      this.writing = false;
      this.hopBusy = false;
    }
  }

  private async nodeAction(op: string, index: number, speedPlan?: SpeedPlan): Promise<void> {
    if (this.switching !== -2 || this.saving || !this.session || !this.profiles.length) {
      return;
    }
    if (this.vpnStatus === VpnState.Starting || this.vpnStatus === VpnState.Stopping ||
      this.vpnStatus === VpnState.Reloading || this.vpnStatus === VpnState.Unconfirmed) {
      this.notifyFailure('请等待 VPN 状态更新');
      return;
    }
    if (op === 'shareNode' || op === 'saveNode') {
      const profile = this.profiles[0];
      const name = profile.nodes[index];
      if (!this.store || !name || profile.protectedConfig) {
        return;
      }
      if (op === 'shareNode') {
        this.editProfile(profile, true, name);
      } else {
        try {
          this.saving = true;
          const detail = await this.store.detail(profile.id);
          const content = await editorJson(detail.content, name);
          if (this.active && this.sheetVisible && this.panel === HdyPanel.Nodes) {
            this.saveNodeCopy(profile, name, content);
          }
        } catch {
          this.toast('无法单独读取此节点');
        } finally {
          this.saving = false;
        }
      }
      return;
    }
    if (op === 'select') {
      const current = this.profiles[0];
      if (current.selected === (index === -1 ? AUTO_NODE : current.nodes[index])) {
        this.sheetVisible = false;
        return;
      }
      if (index === -1 && !this.matchesRegions(current, this.config, this.flags)) {
        this.toast(this.text('没有符合地区限制的节点，请调整自动选择地区或手选节点',
          'No matching nodes. Change the regions or choose a node manually.'));
        return;
      }
      this.switching = index;
    }
    this.issue = '';
    try {
      this.feedback();
      await this.session.run(op, index, this.config, speedPlan);
      if (op === 'clearSpeed') {
        this.toast('已清除带宽测速结果');
        return;
      }
      if (op === 'select') {
        this.record(index === -1 ? '启用自动选择' : '已手动选择节点');
      } else {
        this.record(op === 'wake' ? '已请求唤醒节点' :
          (op === 'test' ? '开始测试延迟' : (op === 'speed' ? '开始测试带宽' : '已取消测速')));
      }
      if (op === 'select' && this.panel === HdyPanel.Nodes) {
        this.sheetVisible = false;
      }
    } catch (reason) {
      this.record(op === 'select' ? '节点切换未完成' : '测速未完成', true);
      this.notifyFailure((reason as Error).message || '节点操作失败');
    } finally {
      this.switching = -2;
    }
  }

  private activeLabel(): string {
    const current = this.profiles[0];
    if (current.selected !== AUTO_NODE) {
      return current.selected;
    }
    if (this.vpnStatus !== VpnState.Connected) {
      return '';
    }
    const index = this.nodeView.distributed ? (this.nodeView.recent ?? -1) : this.nodeView.active;
    return current.nodes[index] ?? '';
  }

  private member(): number {
    const profile = this.profiles[0];
    return profile ? activeMember(profile.selected, profile.nodes, AUTO_NODE, this.nodeView.active,
      !!this.nodeView.distributed, this.nodeView.recent ?? -1) : -1;
  }

  private showInfo(index: number, secondary: boolean = false): void {
    if (!this.profiles.length || this.saving || this.switching !== -2) {
      return;
    }
    this.fromList = this.sheetVisible && this.panel === HdyPanel.Nodes;
    this.infoIndex = index;
    this.infoSecondary = secondary;
    this.showPanel(HdyPanel.Info);
  }

  private async inspect(op: string, index: number, sites: string[] = [],
    secondary: boolean = false): Promise<InfoReply> {
    const profile = secondary ? this.hopProfile() : this.profiles[0];
    const session = this.controller.connectedSession();
    const scope = this.exitScope();
    const stale: InfoReply = { code: 14 };
    if (!this.store || !profile || index < -1 || index >= profile.nodes.length) {
      return stale;
    }
    try {
      let raw: string;
      if (this.vpnStatus === VpnState.Connected) {
        if (!secondary && op === 'providerSearch') {
          const result = JSON.parse(await this.controller.nodeCommand('providerSearch', -1)) as InfoReply;
          if (session !== this.controller.connectedSession()) {
            return stale;
          }
          if (result.code !== 0) {
            return { code: result.code };
          }
          op = 'metadata';
        }
        raw = await this.controller.diagnostics(JSON.stringify({ op: op, index: index, sites: sites,
          secondary: secondary, revision: String(profile.updatedAt) }));
      } else if (op === 'metadata' && index >= 0) {
        raw = await this.store.nodeMetadata(profile, index);
      } else {
        return { code: 19 };
      }
      const current = secondary ? this.hopProfile() : this.profiles[0];
      if (session !== this.controller.connectedSession() || scope !== this.exitScope() || current?.id !== profile.id ||
        current?.updatedAt !== profile.updatedAt) {
        return stale;
      }
      const reply = JSON.parse(raw) as InfoReply;
      if (reply.code === 0 && reply.meta && (!reply.meta.running || op === 'locate' || op === 'services')) {
        if (!secondary) {
          this.flagScope = scope;
          this.flags = rememberFlag(this.flags, reply.meta, profile.nodes.length);
        }
        if (session && !profile.protectedConfig && !this.profiles[0]?.protectedConfig &&
          secondary === this.isHopExit() && reply.meta.index === this.homeMember()) {
          this.observedMember = reply.meta.index;
          this.observedExit = reply.meta.running ? '' : reply.meta.exit.ip;
        }
      }
      return reply;
    } catch {
      return { code: 20 };
    }
  }

  private activeName(): string {
    const label = this.activeLabel();
    return label ? nodeLabel(label) : this.text('自动选择 · ', 'Auto · ') + localizedMode(autoModeLabel(this.config), this.language);
  }

  private chooseGoal(mode: string): void {
    if (!AUTO_MODES.includes(mode) || !this.profiles.length || !this.canChange()) {
      return;
    }
    if ((this.config.autoMode ?? 'lowest') === mode) {
      if (this.profiles[0].selected !== AUTO_NODE) {
        this.nodeAction('select', -1);
      }
      return;
    }
    const next = copySettings(this.config);
    if (!hasCustomInterval(this.config)) {
      next.intervalSec = defaultCheckInterval(mode);
    }
    next.autoMode = mode;
    if (mode !== 'spread') {
      next.balancerStrategy = '';
    }
    const warning = validateSettings(next, this.inputContext().applicationInfo.name);
    if (warning) {
      this.notifyFailure(warning);
      return;
    }
    if (needsTransferConsent(this.config, next)) {
      this.getUIContext().showAlertDialog({
        title: '启用自动传输测速？',
        message: '连接时及之后每 ' + next.intervalSec + ' 秒测速，每轮最多 ' + displaySize(transferBudget(next)) +
          '，另有协议开销。可能消耗移动数据。',
        primaryButton: { value: '取消', action: (): void => {} },
        secondaryButton: { value: '启用', action: (): void => { this.persistSettings(next); } }
      });
    } else {
      this.persistSettings(next);
    }
  }

  private openSetting(section: string): void {
    if (!this.storesReady) {
      return;
    }
    this.sheetVisible = false;
    this.section = section;
    this.tab = 1;
  }

  private offerDeepSearch(token: string): void {
    const cancel = (): void => this.controller.answerProvider(token, 'cancel');
    const buttons: AlertDialogButtonOptions[] = [
      { value: '深度搜索', action: (): void => this.controller.answerProvider(token, 'deep') }
    ];
    if (this.config.chainStatus === 'unblocker' && this.config.chainMode === 'psiphon' && this.config.psiphonRegion) {
      buttons.push({ value: '改为自动地区', action: (): void => { this.changeRegion('', token); } });
    }
    buttons.push({ value: '暂不搜索', action: cancel });
    this.getUIContext().showAlertDialog({
      title: '未找到可用服务器',
      message: '深度搜索会尝试更多服务商线路，可能增加流量和耗电。',
      buttons: buttons, buttonDirection: DialogButtonDirection.VERTICAL, cancel: cancel
    });
  }

  private async changeRegion(region: string, token: string = ''): Promise<void> {
    if (this.config.chainMode !== 'psiphon' || region === this.config.psiphonRegion || this.writing ||
      (token && !this.controller.awaitingProvider(token))) {
      this.controller.answerProvider(token, 'cancel');
      return;
    }
    const next = copySettings(this.config);
    next.psiphonRegion = region;
    next.providerHops = copyProviderHops(this.config.providerHops);
    providerValues(next.providerHops, next.chainStatus ?? 'off')['region'] = region;
    if (!token) {
      await this.persistSettings(next);
      return;
    }
    // A failed provider is still starting. Save only this choice and ask
    // that same attempt to reload on its existing TUN.
    this.writing = true;
    try {
      await saveSettings(this.inputContext(), next);
      this.config = next;
      this.forgetExits();
      this.controller.answerProvider(token, 'any');
      await this.session?.settingsChanged(next);
    } catch {
      this.controller.answerProvider(token, 'cancel');
      this.notifyFailure('无法切换地区，请重试');
    } finally {
      this.writing = false;
    }
  }

  private changeHop(edit: boolean): void {
    if (edit) {
      this.openSetting('chain');
      return;
    }
    const next = copySettings(this.config);
    if (!next.chainStatus || next.chainStatus === 'off') {
      const last = this.lastHop;
      if (!last || last.chainMode !== 'profile') {
        this.openSetting('chain');
        return;
      }
      const extra = this.profiles.find((item: VpnProfile) => item.id === last.chainProfileId);
      next.chainStatus = last.chainStatus;
      next.chainGroup = last.chainGroup;
      next.chainNode = last.chainNode;
      next.chainProfileId = last.chainProfileId;
      if (validateChainSelection(next, this.profiles[0].id, this.profiles[0].selected, extra?.nodes ?? [])) {
        this.openSetting('chain');
        return;
      }
      this.persistSettings(next);
      return;
    }
    const previous = this.config;
    next.chainStatus = 'off';
    next.chainGroup = undefined;
    next.chainMode = 'profile';
    next.chainConsent = '';
    next.chainNode = '';
    next.chainProfileId = '';
    next.psiphonRegion = '';
    this.getUIContext().showAlertDialog({
      title: '关闭链式代理？',
      message: '当前连接将只使用主节点。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '关闭', action: (): void => {
        this.lastHop = previous;
        this.persistSettings(next);
      } }
    });
  }

  private activeMode(): string {
    return this.profiles[0].selected === AUTO_NODE && this.activeLabel() ? autoModeLabel(this.config) : '';
  }

  private activeDescription(): string {
    const mode = this.activeMode();
    const prefix = mode && this.nodeView.distributed ? this.text('最近分配，', 'Last assigned, ') : '';
    return this.text('选择节点，', 'Select proxy, ') + prefix + this.activeName() +
      (mode ? this.text('，自动选择，', ', automatic, ') + localizedMode(mode, this.language) : '');
  }

  private failedLogin(raw: string, session: string): void {
    try {
      const needs = JSON.parse(raw) as VpnHint[];
      if (!Array.isArray(needs) || !needs.length || needs.length > 16 || this.vpnPrompt) {
        return;
      }
      this.pendingLogin = needs.filter((item: VpnHint) => /^[0-9a-f]{64}$/.test(item.key) &&
        ['openvpn-client', 'sstp-client'].includes(item.protocol) && (!!item.missing || !!item.fingerprint));
      this.pendingLoginSession = session;
      this.loginIfNeeded(false);
    } catch {
      // Never show raw endpoint errors or any data outside the signed app.
    }
  }

  private async loginIfNeeded(connect: boolean, retrySession: string = ''): Promise<boolean> {
    const store = this.store;
    const current = this.profiles[0];
    if (!store || !current || !this.visible || this.sheetVisible || this.vpnPrompt || this.readingLogin) {
      return this.readingLogin || !!this.vpnPrompt;
    }
    const profiles = [current];
    if (this.config.chainStatus !== 'off' && this.config.chainProfileId !== current.id) {
      const extra = this.profiles.find((item: VpnProfile): boolean => item.id === this.config.chainProfileId);
      if (extra) {
        profiles.push(extra);
      }
    }
    const failures = this.pendingLogin;
    const session = failures?.length ? this.pendingLoginSession : retrySession;
    this.pendingLogin = undefined;
    this.pendingLoginSession = '';
    this.readingLogin = true;
    try {
      for (const profile of profiles) {
        let next: LoginPrompt | undefined = undefined;
        if (failures?.length) {
          for (const failed of failures) {
            next = await store.vpnPrompt(profile.id, failed);
            if (next) {
              break;
            }
          }
        } else if (profile.needsLogin) {
          next = await store.vpnPrompt(profile.id);
        }
        if (next && this.active && current.id === this.profiles[0]?.id && !this.sheetVisible) {
          this.loginRequested = connect || !!failures?.length;
          this.promptSession = session;
          this.vpnPrompt = next;
          return true;
        }
      }
    } catch {
      this.toast('无法读取节点凭据，请重试');
      return true;
    } finally {
      this.readingLogin = false;
    }
    return false;
  }

  private cancelLogin(): void {
    if (!this.loginBusy) {
      this.vpnPrompt = undefined;
      this.loginRequested = false;
      this.promptSession = '';
    }
  }

  private async submitLogin(user: string, password: string): Promise<void> {
    const prompt = this.vpnPrompt;
    const store = this.store;
    if (!store || !prompt || this.loginBusy || this.saving) {
      return;
    }
    const connect = this.loginRequested;
    const retrySession = this.promptSession;
    const currentId = this.profiles[0]?.id;
    const session = this.controller.settingsSession();
    this.loginBusy = true;
    try {
      await this.session?.cancelOffline();
      await store.saveVpnLogin(prompt, user, password);
      this.profiles = await store.list();
      this.vpnPrompt = undefined;
      this.loginRequested = false;
      this.promptSession = '';
      await this.session?.reset(this.profiles[0]);
      if (!this.active || this.profiles[0]?.id !== currentId || await this.loginIfNeeded(connect, retrySession)) {
        return;
      }
      if (retrySession) {
        if (!this.controller.retryLogin(retrySession)) {
          this.toast('已保存');
        }
      } else if (session && this.controller.settingsSession() === session) {
        this.controller.restart(session);
      } else if (this.vpnStatus === VpnState.Starting || this.vpnStatus === VpnState.Reloading) {
        this.controller.reload(true);
      } else if (connect && (this.vpnStatus === VpnState.Idle || this.vpnStatus === VpnState.Failed)) {
        await this.toggleVpn();
      } else {
        this.toast('已保存');
      }
    } catch {
      this.toast('未能保存节点凭据，请重新打开配置');
    } finally {
      this.loginBusy = false;
    }
  }

  private async toggleVpn(): Promise<void> {
    if ((this.saving && this.vpnStatus !== VpnState.Connected) || this.switching !== -2 || this.vpnStatus === VpnState.Stopping) {
      return;
    }
    this.feedback();
    if (this.vpnStatus === VpnState.Connected || this.vpnStatus === VpnState.Starting ||
      this.vpnStatus === VpnState.Blocked || this.vpnStatus === VpnState.Reloading ||
      this.vpnStatus === VpnState.Unconfirmed) {
      await this.stop();
      return;
    }
    if (this.coreStatus === HdyCoreState.Loading) {
      return;
    }
    if (this.coreStatus === HdyCoreState.Failed) {
      await this.prepare();
      return;
    }
    if (this.profiles.length === 0) {
      this.showPanel(HdyPanel.Add);
      return;
    }
    try {
      this.saving = true;
      await this.session?.cancelOffline();
      if (!this.active || !this.visible || this.sheetVisible || await this.loginIfNeeded(true)) {
        return;
      }
      if (this.active && this.visible && !this.sheetVisible) {
        await this.controller.connect();
      }
    } catch {
      this.vpnStatus = VpnState.Failed;
      this.vpnDetail = '无法启动 VPN，请重试';
    } finally {
      this.saving = false;
    }
  }

  private async stop(): Promise<void> {
    try {
      await this.controller.disconnect();
    } catch {
      this.saving = false;
      this.refreshingId = '';
      this.vpnDetail = '未能断开 VPN，请重试';
      this.issue = this.vpnDetail;
    }
  }

  private clearDraft(): void {
    this.freeChoice = undefined;
    this.periodChanged = false;
    this.period = 0;
    this.hours = '24';
    this.subscriptionLink = false;
    this.authRow = '';
    this.retryFiles = new Map();
    this.pruning = false;
    this.pruneIds = [];
    this.needsUnlock = false;
    this.unlockPassword = '';
    this.unlockRefresh = '';
    this.manual = false;
    this.creatingNode = false;
    this.authRequired = false;
    this.username = '';
    this.password = '';
    this.files = [];
    this.importRows = [];
    this.freeExpanded = false;
    this.editContent('');
    this.inputName = '';
    this.issue = '';
  }

  private editContent(text: string): void {
    if (text !== this.inputText) {
      if (this.freeChoice) {
        this.freeChoice = undefined;
        this.periodChanged = false;
        this.period = 0;
        this.hours = '24';
      }
      this.subscriptionLink = false;
      this.needsUnlock = false;
      this.unlockPassword = '';
      this.unlockRefresh = '';
      this.authRequired = false;
      this.username = '';
      this.password = '';
    }
    // Typing or closing the sheet supersedes any delayed clipboard response.
    ++this.pasteTicket;
    this.pasting = false;
    this.inputText = text;
    this.inputOrigin = this.importOrigin(text);
  }

  private showPanel(panel: HdyPanel): void {
    if (!this.storesReady && panel !== HdyPanel.Logs) {
      return;
    }
    if (this.saving && !(this.batchRunning && (panel === HdyPanel.Profiles || panel === HdyPanel.Updates))) {
      return;
    }
    this.clearDraft();
    if (panel === HdyPanel.Nodes) {
      this.nodeGroup = '';
    }
    this.panel = this.profiles.length === 0 && panel !== HdyPanel.Quick &&
      panel !== HdyPanel.Logs ? HdyPanel.Add : panel;
    this.quickSection = '';
    this.cardView = '';
    this.sheetVisible = true;
    this.pageVisibility();
    if (this.panel === HdyPanel.Nodes && !this.catalog.types.length) {
      this.loadCatalog();
    }
  }

  private loadHopCatalog(): void {
    this.hopCatalog = { types: [], warnings: [] };
    const hop = this.hopProfile();
    if (hop && this.store) {
      this.store.catalog(hop).then((catalog: NodeCatalog) => {
        if (this.active && this.hopProfile()?.id === hop.id && this.hopProfile()?.updatedAt === hop.updatedAt) {
          this.hopCatalog = catalog;
        }
      }).catch((): void => {});
    }
  }

  private loadCatalog(): void {
    const ticket = ++this.catalogTicket;
    const profile = this.profiles[0];
    this.catalog = { types: [], warnings: [] };
    this.loadHopCatalog();
    if (!profile || !this.store) {
      return;
    }
    this.store.catalog(profile).then((catalog: NodeCatalog) => {
      if (ticket === this.catalogTicket && this.profiles[0]?.id === profile.id &&
        this.profiles[0].updatedAt === profile.updatedAt) {
        this.catalog = catalog;
      }
    }).catch((): void => {});
  }

  private async paste(result: PasteButtonOnClickResult): Promise<void> {
    if (result !== PasteButtonOnClickResult.SUCCESS ||
      this.pasting || this.saving || !this.sheetVisible || this.panel !== HdyPanel.Add) {
      return;
    }
    const ticket = ++this.pasteTicket;
    this.pasting = true;
    this.issue = '';
    try {
      // Read only in response to an authorized click. Never poll the clipboard.
      const task: Promise<string[]> = core.readPaste();
      const data = await task;
      if (ticket !== this.pasteTicket || !this.sheetVisible || this.panel !== HdyPanel.Add) {
        return;
      }
      const text = profileText(data);
      if (text) {
        this.showManual(text, this.inputName);
      } else {
        this.issue = '剪贴板中没有可粘贴的文本或链接';
      }
    } catch (err) {
      if (ticket === this.pasteTicket && this.sheetVisible && this.panel === HdyPanel.Add) {
        this.issue = pasteError((err as BusinessError).code);
      }
    } finally {
      if (ticket === this.pasteTicket) {
        this.pasting = false;
      }
    }
  }

  private inputContext(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private showManual(text: string = '', name: string = ''): void {
    this.editContent(text);
    this.creatingNode = false;
    this.inputName = name;
    this.manual = true;
    this.issue = '';
  }

  private addFree(item: FreeEntry): void {
    if (this.saving || !this.sheetVisible || this.panel !== HdyPanel.Add || this.manual) {
      return;
    }
    this.showManual(item.sublink, item.title);
    this.subscriptionLink = true;
    this.freeChoice = item;
    this.periodChanged = true;
    this.period = 2;
    this.hours = '12';
    this.importCurrent();
  }

  private leaveNodeForm(): void {
    if (this.authRow) {
      this.endFileAuth();
      return;
    }
    if (!this.creatingNode) {
      this.clearDraft();
      return;
    }
    this.getUIContext().getFocusController().clearFocus();
    this.showManual('', this.inputName);
  }

  private emptyProfile(): VpnProfile {
    return { id: '', name: this.inputName.trim(), remote: false, selected: '', updatedAt: 0, nodes: [],
      upload: 0, download: 0, total: 0, expire: 0 };
  }

  private async createProfile(name: string, body: string): Promise<boolean> {
    const store = this.store;
    if (!store || !this.creatingNode || this.saving || !body.trim().startsWith('{')) {
      return false;
    }
    return this.apply(async (): Promise<void> => {
      const saved = await store.importProfile(body, name, '', true);
      this.toast('已添加，' + nodeReport(saved.nodes.length, saved.omissions, true));
    }, 'import');
  }

  private pasteClicked(result: PasteButtonOnClickResult, code: number): void {
    if (result === PasteButtonOnClickResult.SUCCESS) {
      this.paste(result);
    } else {
      this.issue = code === 2 ? '请收起键盘后重试，或长按输入框粘贴' : '未获得粘贴授权，请长按输入框粘贴';
    }
  }

  private async chooseImport(action: string): Promise<void> {
    if (this.picking || this.pasting || this.saving) {
      return;
    }
    if (action === 'manual') {
      this.showManual();
      return;
    }
    this.picking = true;
    this.issue = '';
    const ticket = this.pasteTicket;
    try {
      const context = this.inputContext();
      const items = action === 'file' ? await pickProfiles(context) : await scanProfile(context, action === 'album');
      if (this.active && this.sheetVisible && this.panel === HdyPanel.Add && this.pasteTicket === ticket) {
        this.preview(items);
      }
    } catch (reason) {
      if (this.pasteTicket === ticket) {
        this.issue = (reason as Error).message || '无法读取配置';
      }
    } finally {
      this.picking = false;
    }
  }

  private preview(items: ProfileInput[]): void {
    if (items.length === 1 && !items[0].error) {
      this.showManual(items[0].text, items[0].name);
      this.subscriptionLink = !!items[0].subscriptionLink;
    } else if (items.length) {
      this.files = items;
      this.manual = true;
      this.issue = '';
    }
  }

  // Never replace an open editor or fetch a URL supplied by another application
  // before the user has seen the import and explicitly pressed Add.
  private async incoming(): Promise<void> {
    if (this.welcoming) {
      return;
    }
    if (!this.active || !this.visible || this.sheetVisible || this.saving || this.receiving || this.vpnPrompt || this.readingLogin ||
      this.coreStatus !== HdyCoreState.Ready || !this.incomingSerial) {
      return;
    }
    this.receiving = true;
    try {
      const items = await consumeIncoming((link: string): void => {
        this.showPanel(HdyPanel.Quick);
        this.routeLink = link;
        this.quickSection = 'exchange';
      });
      if (items.length && this.active) {
        this.pendingInputs = this.pendingInputs.concat(items);
      }
      if (this.active && this.visible && !this.sheetVisible && !this.saving && this.pendingInputs.length) {
        this.showPanel(HdyPanel.Add);
        this.preview(this.pendingInputs);
        this.pendingInputs = [];
      }
    } catch (reason) {
      this.notifyFailure((reason as Error).message || '无法打开配置');
    } finally {
      this.receiving = false;
    }
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message, duration: message.includes('\n') ? 5000 : 2200 });
    } catch {
      // The window can be destroyed while a network request is outstanding.
    }
  }

  private notifyFailure(detail: string): void {
    if (/失败|无法|错误/.test(detail)) {
      this.record('操作失败', true);
    }
    this.toast(detail);
  }

  private refreshed(id: string): void {
    const item = this.profiles.find((profile: VpnProfile): boolean => profile.id === id);
    const message = item ? '订阅已更新，共 ' + nodeReport(item.nodes.length, item.omissions, true) : '订阅已更新';
    this.record(message, skippedNodes(item?.omissions) > 0);
    this.toast(this.downloadNotice ? message + '，' + this.downloadNotice : message);
    this.downloadNotice = '';
    this.flash(id, false);
  }

  private flash(id: string, failed: boolean): void {
    clearTimeout(this.flashTimer);
    this.outcome = failed ? -1 : 1;
    this.outcomeId = id;
    this.syncDesktop();
    this.flashTimer = setTimeout((): void => {
      this.outcomeId = '';
      this.outcome = 0;
      this.syncDesktop();
    }, 2000);
  }

  private canChange(): boolean {
    if (!this.active) {
      return false;
    }
    if (!this.store || this.saving || this.switching !== -2) {
      this.notifyFailure(this.switching !== -2 ? '请等待节点切换完成' : '配置正在处理中，请稍后重试');
      return false;
    }
    if (this.vpnStatus === VpnState.Stopping || this.vpnStatus === VpnState.Starting ||
      this.vpnStatus === VpnState.Reloading || this.vpnStatus === VpnState.Unconfirmed) {
      this.notifyFailure('请等待 VPN 状态更新');
      return false;
    }
    return true;
  }

  private async saveKeep(profile: VpnProfile, value: KeepTop): Promise<boolean> {
    const store = this.store;
    if (!store) {
      return false;
    }
    const ok = await this.apply((): Promise<void> => store.saveKeep(profile, value), 'keep', profile.id);
    if (ok) {
      this.toast('已保存');
    }
    return ok;
  }

  // Commit and validate while the old tunnel still works. Collapse changes to the
  // active profile and its fixed hop into at most one restart per operation.
  private beginProfileChange(kind: string, id: string): void {
    this.saving = true;
    this.refreshingId = kind === 'refresh' ? id : '';
    if (kind === 'refresh') {
      this.syncDesktop();
    }
    if (kind === 'refresh' || kind === 'batch' || kind === 'import') {
      this.download = new SubscriptionJob((value: string, active: boolean): void => {
        this.requestStatus = value;
        this.canCancel = active;
      });
    }
    this.issue = '';
    this.unchanged = [];
  }

  private async syncProfileSession(kind: string, id: string, session: string, before: VpnProfile[]): Promise<void> {
    const chainId = this.config.chainStatus !== 'off' ? this.config.chainProfileId || '' : '';
    const restart = needsRestart(before, this.profiles, chainId, this.unchanged);
    if (kind === 'remove') {
      if (this.detailId === id) {
        this.panel = HdyPanel.Profiles;
      }
      this.batchRows = this.batchRows.filter((row: UpdateRow): boolean => row.id !== id);
    }
    this.syncDesktop();
    if (restart || before[0]?.id !== this.profiles[0]?.id) {
      this.forgetExits();
      if (this.panel === HdyPanel.Info && this.sheetVisible) {
        this.sheetVisible = false;
      }
    }
    if (session && this.controller.settingsSession() === session) {
      if (kind === 'remove' && id === before[0]?.id) {
        await this.stop();
      } else if (restart) {
        this.record('配置已更改，正在重新连接');
        this.controller.restart(session);
      }
    }
    if ((kind === 'remove' || kind === 'prune') && this.config.ruleChoices?.length) {
      await this.pruneRuleChoices();
    }
    if (kind !== 'pin') {
      if (kind !== 'keep') {
        this.loadCatalog();
      }
      await this.session?.reset(this.profiles[0]);
    }
  }

  private showProfileResult(kind: string, id: string, before: VpnProfile[]): void {
    if (kind === 'refresh') {
      this.refreshed(id);
    } else if (kind === 'edit' || kind === 'remove') {
      const edited = this.profiles.find((item: VpnProfile): boolean => item.id === id);
      const changed = edited && before.some((item: VpnProfile): boolean =>
        item.id === id && item.updatedAt !== edited.updatedAt);
      this.toast(edited && changed ? '已保存，' + nodeReport(edited.nodes.length, edited.omissions, true) :
        (kind === 'edit' ? '已保存' : '已删除'));
      this.backToProfiles();
    } else if (kind === 'import' || kind === 'select') {
      this.tab = 0;
      this.section = '';
      this.loginAfterSheet = !!this.profiles[0]?.needsLogin;
      if (!this.importRows.length) {
        this.sheetVisible = false;
        this.clearDraft();
      }
    }
  }

  private async refreshFailed(id: string, detail: string, unlock: boolean): Promise<void> {
    this.record('订阅更新失败', true);
    this.toast('更新失败，' + detail);
    this.flash(id, true);
    try {
      const updated = await this.store?.list();
      if (updated && this.active) {
        this.profiles = updated;
      }
    } catch {
      // Keep the previous list when storage itself is unavailable.
    }
    if (unlock && this.active && this.visible) {
      this.clearDraft();
      this.panel = HdyPanel.Add;
      this.manual = true;
      this.needsUnlock = true;
      this.unlockRefresh = id;
      this.sheetVisible = true;
      this.issue = detail;
    }
  }

  private async profileChangeFailed(kind: string, id: string, error: Error): Promise<void> {
    if (this.download?.cancelled) {
      this.toast('已取消下载');
      return;
    }
    const detail = profileFailure(error?.message, '未能保存配置，请重试');
    const challenge = profileChallenge(error);
    if (kind === 'refresh') {
      await this.refreshFailed(id, detail, challenge === 'unlock');
    } else if (kind === 'import' && this.sheetVisible) {
      this.issue = this.importRows.length && !this.authRow ? '' : detail;
      if (!this.files.length && !this.importRows.length) {
        if (challenge === 'unlock') {
          this.needsUnlock = true;
        } else if (challenge === 'auth') {
          this.authRequired = true;
        }
      }
    } else {
      this.notifyFailure(detail);
    }
  }

  private async apply(task: () => Promise<void>, kind: string, id: string = ''): Promise<boolean> {
    if (!this.canChange() || !this.store) {
      return false;
    }
    this.beginProfileChange(kind, id);
    const session = this.controller.settingsSession();
    const before = this.profiles;
    try {
      if (kind !== 'pin') {
        await this.session?.cancelOffline();
      }
      if (!this.active) {
        return false;
      }
      await task();
      if (!this.active) {
        return false;
      }
      const updated = await this.store.list();
      if (!this.active) {
        return false;
      }
      this.profiles = updated;
      await this.syncProfileSession(kind, id, session, before);
      if (!this.active) {
        return false;
      }
      this.showProfileResult(kind, id, before);
      return true;
    } catch (err) {
      if (this.active) {
        await this.profileChangeFailed(kind, id, err as Error);
        if (this.active) {
          this.session?.display(this.visible, this.panel === HdyPanel.Nodes && this.sheetVisible);
        }
      }
      return false;
    } finally {
      this.download = undefined;
      this.requestStatus = '';
      this.canCancel = false;
      this.saving = false;
      this.refreshingId = '';
      if (kind === 'refresh') { this.syncDesktop(); }
      this.incoming();
    }
  }

  private allowDirect(): Promise<boolean> {
    if (!this.active || !this.visible || !this.sheetVisible || this.config.killSwitch || this.config.chainStatus !== 'off' ||
      this.vpnStatus !== VpnState.Idle) {
      throw new Error('请先断开连接并关闭断网保护和链式代理');
    }
    return new Promise<boolean>((resolve: (value: boolean) => void): void => {
      this.getUIContext().showAlertDialog({
        title: '使用无服务器直连？',
        message: '此配置不经过远端代理。网站会看到本机网络的公网地址，运营商也能看到连接目标。',
        primaryButton: { value: '取消', action: (): void => resolve(false) },
        secondaryButton: { value: '同意直连', action: (): void => resolve(this.active && this.visible &&
          this.sheetVisible && !this.config.killSwitch && this.config.chainStatus === 'off' && this.vpnStatus === VpnState.Idle) },
        cancel: (): void => resolve(false)
      });
    });
  }

  private chooseDuplicate(): Promise<number> {
    return new Promise<number>((resolve: (choice: number) => void): void => {
      this.getUIContext().showAlertDialog({
        title: '配置文件已存在',
        message: this.files.length > 1 ? '本次选择将用于这批文件中的所有重复配置。' :
          '更新并使用已有配置，还是另存一份副本？',
        primaryButton: { value: '另存副本', action: (): void => resolve(2) },
        secondaryButton: { value: '使用已有配置', action: (): void => resolve(1) },
        cancel: (): void => resolve(0)
      });
    });
  }

  private importOrigin(text: string): string {
    if (text.length > 65536) {
      return '';
    }
    try {
      return subscriptionOrigin(profileSource(normalizeProfileLink(text)));
    } catch {
      return '';
    }
  }

  private sourceOrigin(): string {
    return this.authRow ? this.importOrigin(this.retryFiles.get(this.authRow)?.text ?? '') : this.inputOrigin;
  }

  private beginFileAuth(row: UpdateRow): void {
    if (!row.challenge || this.saving || !this.retryFiles.has(row.id)) {
      return;
    }
    this.endFileAuth();
    this.authRow = row.id;
    this.authRequired = row.challenge === 'auth' || row.challenge === 'both';
    this.needsUnlock = row.challenge === 'unlock' || row.challenge === 'both';
    this.manual = true;
  }

  private endFileAuth(): void {
    this.authRow = '';
    this.username = '';
    this.password = '';
    this.unlockPassword = '';
    this.authRequired = false;
    this.needsUnlock = false;
    this.manual = false;
    this.issue = '';
  }

  private async importCurrent(): Promise<void> {
    if (!this.store || this.saving) {
      return;
    }
    const retry = this.authRow ? this.retryFiles.get(this.authRow) : undefined;
    const retryId = this.authRow;
    if (retryId && !retry) {
      return;
    }
    const items: ProfileInput[] = retry ? [retry] : this.files.length ? this.files :
      [{ name: this.inputName.trim(), text: this.inputText.trim(), subscriptionLink: this.subscriptionLink }];
    const interval = !this.files.length && !retry && this.periodChanged && this.importOrigin(this.inputText) ?
      (this.period === 2 ? Number(this.hours) : -this.period) : undefined;
    if (interval !== undefined && this.period === 2 &&
      (!/^\d{1,4}$/.test(this.hours) || interval < 1 || interval > MAX_INTERVAL_HOURS)) {
      this.issue = '请输入 1 到 ' + MAX_INTERVAL_HOURS + ' 之间的小时数';
      return;
    }
    const features = !retry && !this.files.length && this.freeChoice?.sublink === this.inputText ?
      this.freeChoice?.features : undefined;
    const secret = this.needsUnlock && !this.files.length ? this.unlockPassword : '';
    this.unlockPassword = '';
    const auth: ProfileAuth | undefined = this.authRequired && !this.files.length ?
      { username: this.username.trim(), password: this.password } : undefined;
    const store = this.store;
    await this.apply(async (): Promise<void> => {
      let decision = -1;
      const rows: UpdateRow[] = [];
      const challenges = new Map<string, ProfileInput>();
      let totalNodes = 0;
      for (const item of items) {
        if (this.download?.cancelled) {
          break;
        }
        if (!this.active) {
          return;
        }
        const title = importLabel(item.fileName || item.name, rows.length);
        const rowId = retryId || 'import-' + rows.length;
        try {
          if (item.error) {
            throw new Error(item.error);
          }
          const input = normalizeProfileLink(item.text.trim());
          const existing = await store.findSource(input);
          if (existing && decision === -1) {
            decision = await this.chooseDuplicate();
          }
          if (existing && decision === 0) {
            throw new Error('已取消重复导入');
          }
          if (!this.active) {
            return;
          }
          let result: VpnProfile;
          if (existing && decision === 1) {
            const list = await store.list();
            const match = list.find((value: VpnProfile): boolean => value.id === existing);
            if (!match) {
              throw new Error('配置已失效');
            }
            if (match.serverless && !await this.allowDirect()) {
              throw new Error('未同意无服务器直连');
            }
            result = match.remote ? await store.refresh(existing, this.config.userAgent, auth, secret,
              this.download, interval, features) : match;
            if (result.contentChanged === false) {
              this.unchanged.push(existing);
            }
            if (existing !== list[0].id) {
              await store.select(existing, result.selected);
            }
          } else {
            result = await store.importProfile(input, item.name.trim(), this.config.userAgent, !!existing, auth, secret,
              item.subscriptionLink || wrappedSubscription(item.text), this.download, interval, features,
              (): Promise<boolean> => this.allowDirect());
          }
          rows.push(savedRow(rowId, title, result, items.length === 1));
          totalNodes += result.nodes.length;
        } catch (reason) {
          if (this.download?.cancelled) {
            break;
          }
          const error = reason as Error;
          const message = profileFailure(error?.message, '导入失败，请检查配置');
          const challenge = profileChallenge(error, !!auth);
          if (challenge && items.length === 1 && !retryId && !item.error) {
            // Keep the typed challenge intact for the single-input form.
            throw error;
          }
          if (challenge && !item.error) {
            challenges.set(rowId, item);
          }
          rows.push({ id: rowId, name: title, failed: true, result: message, challenge: challenge });
        }
      }
      if (!this.active) {
        return;
      }
      if (this.download?.cancelled) {
        if (!totalNodes) {
          throw new Error('已取消下载');
        }
        this.clearDraft();
        this.retryFiles = challenges;
        this.importRows = rows;
        this.toast('已停止导入，' + updateSummary(rows, true));
        return;
      }
      if (retryId) {
        const row = rows[0];
        if (!row.failed) {
          this.retryFiles.delete(retryId);
          this.endFileAuth();
        } else {
          row.challenge = row.challenge || (this.authRequired ? (this.needsUnlock ? 'both' : 'auth') : 'unlock');
          this.needsUnlock = row.challenge !== 'auth';
          this.authRequired = row.challenge !== 'unlock';
          this.issue = row.result;
        }
        this.importRows = this.importRows.map((old: UpdateRow): UpdateRow => {
          if (old.id !== retryId) {
            return old;
          }
          row.name = old.name;
          return row;
        });
        if (!totalNodes) {
          throw new Error(row.result);
        }
        return;
      }
      if (rows.length > 1 && rows.some((row: UpdateRow): boolean => row.failed || !!row.skipped || !!row.filtered || !!row.notice)) {
        // Only challenged inputs survive in memory until the result sheet closes.
        this.clearDraft();
        this.retryFiles = challenges;
        this.importRows = rows;
      }
      if (!totalNodes) {
        throw new Error(rows[0]?.result || '请选择配置文件');
      }
      if (rows.length === 1) {
        this.toast((decision === 1 ? '已使用已有配置，' : '已添加，') + rows[0].result);
      } else if (!this.importRows.length) {
        this.toast('已导入 ' + rows.length + ' 份配置，共 ' + totalNodes + ' 个节点');
      }
    }, 'import');
  }

  private selectProfile(profile: VpnProfile, node: string): void {
    if (this.config.chainGroup && this.config.chainProfileId === profile.id) {
      this.notifyFailure('此配置正在作为第二跳，请先更改链式代理');
      return;
    }
    if (this.profiles[0].id === profile.id && node === profile.selected) {
      this.sheetVisible = false;
      return;
    }
    this.apply(async (): Promise<void> => {
      if (profile.serverless && this.profiles[0].id !== profile.id && !await this.allowDirect()) {
        throw new Error('未同意无服务器直连');
      }
      await this.store?.select(profile.id, node);
    }, 'select');
  }

  private refreshProfile(id: string): void {
    this.apply(async (): Promise<void> => {
      const result = await this.store?.refresh(id, this.config.userAgent, undefined, undefined, this.download);
      this.downloadNotice = result?.downloadNotice ?? '';
      if (result?.contentChanged === false) {
        this.unchanged.push(id);
      }
    }, 'refresh', id);
  }

  private async retryUnlock(): Promise<void> {
    const id = this.unlockRefresh;
    const password = this.unlockPassword;
    this.unlockPassword = '';
    if (await this.apply(async (): Promise<void> => {
      const result = await this.store?.refresh(id, this.config.userAgent, undefined, password, this.download);
      this.downloadNotice = result?.downloadNotice ?? '';
      if (result?.contentChanged === false) {
        this.unchanged.push(id);
      }
    }, 'refresh', id)) {
      this.clearDraft();
      this.sheetVisible = false;
    }
  }

  private unlockSaved(password: string): void {
    const item = this.detailProfile();
    this.apply(async (): Promise<void> => {
      await this.store?.unlock(item.id, password, item.updatedAt);
    }, 'edit', item.id);
  }

  private pinProfile(item: VpnProfile): void {
    this.apply(async (): Promise<void> => {
      await this.store?.pin(item.id, !item.pinned);
    }, 'pin');
  }

  private backToProfiles(): void {
    if (!this.profiles.length) {
      this.sheetVisible = false;
    } else {
      this.panel = HdyPanel.Profiles;
    }
    this.detailId = '';
  }

  private saveNodeCopy(parent: VpnProfile, name: string, content: string): void {
    const store = this.store;
    if (!store || parent.protectedConfig || !content) {
      return;
    }
    this.getUIContext().showAlertDialog({
      title: '另存为本地配置？',
      message: '将保存节点和所需的前置节点。当前订阅和连接保持不变。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '保存并编辑', action: async (): Promise<void> => {
        if (!this.active || !this.sheetVisible || this.saving) {
          return;
        }
        let copy: VpnProfile | undefined = undefined;
        const ok = await this.apply(async (): Promise<void> => {
          copy = await store.saveLocalNode(parent, name, content);
        }, 'copy');
        if (ok && copy && this.active && this.sheetVisible) {
          this.editProfile(copy, false, '', true);
        }
      } }
    });
  }

  private editProfile(item: VpnProfile, share: boolean, node: string = '', editLocal: boolean = false): void {
    this.detailId = item.id;
    this.shareTag = node;
    this.editLocalFirst = editLocal;
    this.shareFirst = share;
    this.panel = HdyPanel.Details;
  }

  private detailProfile(): VpnProfile {
    return this.profiles.find((p: VpnProfile): boolean => p.id === this.detailId) ?? this.profiles[0];
  }

  private saveDetail(name: string, content: string, hours: number, auth?: ProfileAuth,
    filter?: ProfileFilter, hints?: string[]): Promise<boolean> {
    const profile = this.detailProfile();
    return this.apply(async (): Promise<void> => {
      if (hints) {
        await this.store?.edit(profile.id, name, content, hours, profile.updatedAt, auth, filter, hints);
      } else {
        await this.store?.edit(profile.id, name, content, hours, profile.updatedAt, auth, filter);
      }
    }, 'edit', profile.id);
  }

  private removeProfile(id: string): void {
    const live = (this.vpnStatus === VpnState.Connected || this.vpnStatus === VpnState.Blocked) &&
      this.profiles[0]?.id === id;
    this.getUIContext().showAlertDialog({
      title: '删除此配置文件？',
      message: live ? '删除后将断开当前 VPN。此操作无法撤销。' : '此操作无法撤销。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '删除', fontColor: $r('app.color.ui_error'), action: (): void => {
        this.apply(async (): Promise<void> => { await this.store?.remove(id); }, 'remove', id);
      } }
    });
  }

  private async checkAppLists(now: number): Promise<void> {
    const before = this.config;
    // Changing which apps are captured requires a new system VPN. Do not
    // silently tear down a live tunnel to apply a daily list refresh.
    const current = (): boolean => this.active && this.visible && this.vpnStatus === VpnState.Idle &&
      this.config === before && !this.saving && !this.writing && !this.sheetVisible && !this.section;
    if (this.checkingApps || now < this.nextAppAttempt || !current() || !suggestionsDue(before, now)) {
      return;
    }
    this.checkingApps = true;
    try {
      const next = await scheduledAppLists(this.inputContext(), before, current);
      if (next && current() && await this.persistSettings(next)) {
        this.record('分应用推荐名单已更新');
      }
    } catch {
      if (current()) {
        this.nextAppAttempt = Date.now() + 3600000;
        this.record('分应用推荐更新失败，已保留原名单', true);
      }
    } finally {
      this.checkingApps = false;
    }
  }

  private scheduleUpdates(delay: number = CHECK_MS): void {
    clearTimeout(this.updateTimer);
    if (!this.visible || !this.active || this.coreStatus !== HdyCoreState.Ready) {
      return;
    }
    this.updateTimer = setTimeout((): void => {
      if (!this.visible || !this.active) {
        return;
      }
      if (this.saving || this.sheetVisible || this.switching !== -2 || this.nodeView.testing ||
        this.vpnStatus === VpnState.Starting || this.vpnStatus === VpnState.Stopping ||
        this.vpnStatus === VpnState.Unconfirmed) {
        this.scheduleUpdates(30000);
        return;
      }
      const now = Date.now();
      const due = this.profiles.filter((item: VpnProfile): boolean => isDue(item, now));
      if (due.length) {
        this.batchUpdate(due, true);
      } else {
        this.checkAppLists(now);
      }
      this.scheduleUpdates();
    }, delay);
  }

  private async batchUpdate(targets: VpnProfile[], automatic: boolean = false): Promise<void> {
    const store = this.store;
    const remote = targets.filter((item: VpnProfile): boolean => item.remote);
    if (!store || !remote.length || !this.canChange()) {
      return;
    }
    this.batchRows = [];
    this.batchRunning = true;
    this.showBatch = !automatic;
    this.batchStopped = false;
    if (!automatic) {
      this.panel = HdyPanel.Updates;
    }
    const ok = await this.apply(async (): Promise<void> => {
      this.unchanged = await refreshBatch(remote,
        (id: string): Promise<VpnProfile> => store.refresh(id, this.config.userAgent, undefined, undefined, this.download),
        (rows: UpdateRow[], id: string): void => {
          if (this.active) {
            this.batchRows = rows;
            this.refreshingId = id;
          }
        }, (): boolean => !!this.download?.cancelled || !this.active || (automatic && !this.visible));
      this.batchStopped = !!this.download?.cancelled;
    }, 'batch');
    this.batchRunning = false;
    if (ok && this.active) {
      const summary = (this.batchStopped ? '已停止，' : '') + updateSummary(this.batchRows);
      this.record((automatic ? '定时更新 · ' : '批量更新 · ') + summary,
        this.batchRows.some((row: UpdateRow): boolean => row.failed || !!row.skipped));
      if (this.panel !== HdyPanel.Updates || !this.sheetVisible) {
        this.toast(summary);
      }
    }
  }

  private failedProfiles(): VpnProfile[] {
    return this.profiles.filter((p: VpnProfile): boolean =>
      this.batchRows.some((row: UpdateRow): boolean => row.failed && row.id === p.id));
  }

  private staleProfiles(): VpnProfile[] {
    const now = Date.now();
    return this.profiles.filter((p: VpnProfile): boolean => isStale(p, now) && p.id !== this.profiles[0].id &&
      p.id !== this.config.chainProfileId);
  }

  private clearStale(): void {
    const stale = this.staleProfiles().filter((p: VpnProfile): boolean => this.pruneIds.includes(p.id));
    if (!stale.length || this.saving) {
      return;
    }
    this.getUIContext().showAlertDialog({
      title: '删除选中的 ' + stale.length + ' 个订阅？',
      message: '将同时移除本地配置和测速记录。删除后无法恢复。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '删除', fontColor: $r('app.color.ui_error'), action: (): void => {
        this.apply(async (): Promise<void> => {
          const current = this.staleProfiles();
          if (stale.some((p: VpnProfile): boolean => !current.some(c => c.id === p.id && c.updatedAt === p.updatedAt))) {
            throw new Error('配置已更新，请重新打开后编辑');
          }
          await this.store?.removeFailed(stale);
          this.batchRows = this.batchRows.filter((row: UpdateRow) => !stale.some(p => p.id === row.id));
          this.pruneIds = [];
          this.pruning = false;
          this.toast('已删除 ' + stale.length + ' 个订阅');
          this.panel = this.batchRows.length ? HdyPanel.Updates : HdyPanel.Profiles;
        }, 'prune');
      } }
    });
  }

  private shouldHold(): boolean {
    return !!this.config.killSwitch && this.config.killSwitchHold !== false &&
      (this.vpnStatus === VpnState.Connected || this.vpnStatus === VpnState.Blocked ||
      this.vpnStatus === VpnState.Starting || this.vpnStatus === VpnState.Reloading ||
      this.vpnStatus === VpnState.Unconfirmed);
  }

  private statusText(): string {
    switch (this.vpnStatus) {
      case VpnState.Starting:
        return this.text('连接中…', 'Connecting…');
      case VpnState.Reloading:
        return this.text('正在应用设置…', 'Applying settings…');
      case VpnState.Blocked:
        return this.text('断网保护中', 'Kill switch active');
      case VpnState.Unconfirmed:
        return this.text('VPN 状态未确认', 'VPN status unknown');
      case VpnState.Connected:
        return this.config.serviceMode === 'proxy' ? this.text('代理已启动', 'Proxy active') : this.text('已连接', 'Connected');
      case VpnState.Stopping:
        return this.text('断开连接中…', 'Disconnecting…');
      case VpnState.Failed:
        return this.text('无法连接', 'Connection failed');
      default:
        if (this.coreStatus === HdyCoreState.Failed) {
          return this.text('点击重试', 'Tap to retry');
        }
        return this.coreStatus === HdyCoreState.Ready ? this.text('点击连接', 'Tap to connect') : this.text('正在准备…', 'Preparing…');
    }
  }

  private panelTitle(): string {
    switch (this.panel) {
      case HdyPanel.Profiles:
        return this.text('配置文件', 'Profiles');
      case HdyPanel.Updates:
        return this.pruning ? this.text('清理长期失败的订阅', 'Clean up failed profiles') : this.text('更新订阅', 'Update subscriptions');
      case HdyPanel.Nodes:
        return this.text('节点', 'Proxies');
      case HdyPanel.Info:
        return this.text('节点详情', 'Proxy details');
      case HdyPanel.Health:
        return this.text('连接健康', 'Connection health');
      case HdyPanel.Logs:
        return this.text('日志', 'Logs');
      default:
        return this.authRow ? (this.authRequired ? this.text('订阅认证', 'Subscription login') : this.text('解锁配置', 'Unlock profile')) :
          (this.importRows.length ? this.text('导入结果', 'Import results') : this.text('添加配置文件', 'Add profile'));
    }
  }
  @Builder
  addForm() {
    if (this.unlockRefresh) {
      this.passwordField()
      Button(this.text('解锁并更新', 'Unlock and update')).id('hdy-refresh-unlock').width('100%').height(48)
        .backgroundColor($r('app.color.ui_accent')).fontColor($r('app.color.ui_control'))
        .enabled(!!this.unlockPassword && !this.saving)
        .onClick((): void => { this.retryUnlock(); })
    } else if (this.creatingNode) {
      HdyProfileDetails({ profile: this.emptyProfile(), busy: this.saving, creating: true,
        controller: this.detailsController,
        onSave: (name: string, body: string): Promise<boolean> => this.createProfile(name, body),
        onBack: (): void => this.leaveNodeForm() }).layoutWeight(1)
    } else {
      this.manualContent()
    }
  }

  @Builder
  passwordField() {
    Column({ space: 8 }) {
      TextInput({ text: this.unlockPassword, placeholder: '配置解锁密码' })
        .id('hdy-unlock-password').type(InputType.Password).enableAutoFill(false).height(48).maxLength(1024)
        .backgroundColor($r('app.color.ui_surface')).fontColor($r('app.color.ui_text'))
        .placeholderColor($r('app.color.ui_secondary')).borderRadius(14)
        .onChange((value: string): void => { this.unlockPassword = value; })
      Text('打开密码仅用于本次导入。提供解密密码会保存可编辑的配置。')
        .fontSize(13).fontColor($r('app.color.ui_secondary')).width('100%')
    }.width('100%')
  }

  @Builder
  sourceHeader() {
    if (this.sourceOrigin()) {
      Row({ space: 9 }) {
        SymbolGlyph(this.sourceOrigin().startsWith('https://') ? $r('sys.symbol.lock') : $r('sys.symbol.exclamationmark_triangle'))
          .fontSize('19vp').fontColor([this.sourceOrigin().startsWith('https://') ?
            $r('app.color.ui_accent') : $r('app.color.ui_error')])
        Text(this.sourceOrigin()).fontSize(16).fontWeight(FontWeight.Medium).layoutWeight(1)
          .wordBreak(WordBreak.BREAK_ALL).fontColor($r('app.color.ui_text')).id('hdy-import-origin').privacySensitive(true)
      }
      .width('100%').padding(12).borderRadius(14).backgroundColor($r('app.color.ui_container'))
      .transition(TransitionEffect.OPACITY)
    }
  }

  @Builder
  fileAuthForm() {
    Scroll() {
      Column({ space: 12 }) {
        Text(this.importRows.find(r => r.id === this.authRow)?.name ?? '').fontSize(16)
          .fontColor($r('app.color.ui_text')).width('100%').privacySensitive(true)
        this.sourceHeader()
        if (this.authRequired) {
          TextInput({ text: this.username, placeholder: '订阅用户名' }).id('hdy-file-user')
            .height(48).maxLength(256).enableAutoFill(false).onChange((text: string): void => { this.username = text; })
          TextInput({ text: this.password, placeholder: '订阅密码' }).id('hdy-file-secret')
            .height(48).maxLength(1024).type(InputType.Password).enableAutoFill(false).copyOption(CopyOptions.None)
            .onChange((text: string): void => { this.password = text; })
        }
        if (this.needsUnlock) {
          this.passwordField()
        }
      }.width('100%').enabled(!this.saving)
    }.layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
    Button('重新导入').width('100%').height(48).id('hdy-file-retry')
      .enabled(!this.saving && (!this.authRequired || !!this.username.trim()) && (!this.needsUnlock || !!this.unlockPassword))
      .backgroundColor($r('app.color.ui_accent')).fontColor($r('app.color.ui_control'))
      .onClick((): void => { this.importCurrent(); })
  }

  @Builder
  importPeriod() {
    Row({ space: 8 }) {
      Text('自动更新').fontSize(15).fontColor($r('app.color.ui_text')).layoutWeight(1)
      Select([{ value: '跟随订阅' }, { value: '关闭' }, { value: '自定义' }])
        .id('hdy-add-period').selected(this.period).font({ size: 15 }).height(44)
        .value(this.period === 0 ? '跟随订阅' : (this.period === 1 ? '关闭' : '自定义'))
        .onSelect((index: number): void => {
          this.periodChanged = true;
          this.period = index;
          this.issue = '';
        })
      if (this.period === 2) {
        TextInput({ text: this.hours }).type(InputType.Number).maxLength(4).height(44).width(70).padding(8)
          .id('hdy-add-hours').accessibilityText('更新间隔，小时').onChange((n: string): void => {
            this.hours = n;
            this.issue = '';
          })
        Text('小时').fontSize(14).fontColor($r('app.color.ui_secondary'))
      }
    }.width('100%').constraintSize({ minHeight: 44 })
  }

  @Builder
  manualContent() {
    Column({ space: 16 }) {
      Scroll() {
        Column({ space: 16 }) {
          this.sourceHeader()
          if (this.inputOrigin) {
            this.importPeriod()
          }
          Row({ space: 10 }) {
            TextInput({ text: this.inputName, placeholder: '名称（可选）' })
              .layoutWeight(1)
              .height(52).id('hdy-add-name')
              .maxLength(80)
              .backgroundColor($r('app.color.ui_surface'))
              .borderRadius(14)
              .onChange((name: string): void => {
                this.inputName = name;
              })
            if (!this.inputText.trim() && !this.authRequired) {
              Button(this.text('新建配置', 'Create'))
                .id('hdy-new-node')
                .height(46).fontSize(15)
                .padding({ left: 14, right: 14 })
                .labelStyle({ maxLines: 1, minFontSize: 12, maxFontSize: 15 })
                .fontColor($r('app.color.ui_accent'))
                .backgroundColor($r('app.color.ui_container'))
                .enabled(!this.pasting && !this.saving)
                .onClick((): void => {
                  this.getUIContext().getFocusController().clearFocus();
                  this.issue = '';
                  this.creatingNode = true;
                })
            }
          }.width('100%')
          if (this.authRequired) {
            TextInput({ text: this.username, placeholder: '订阅用户名' })
              .id('hdy-auth-user').enableAutoFill(false).maxLength(256).height(48)
              .onChange((value: string): void => { this.username = value; })
            TextInput({ text: this.password, placeholder: '密码' })
              .id('hdy-auth-secret').enableAutoFill(false).type(InputType.Password).maxLength(1024).height(48)
              .onChange((value: string): void => { this.password = value; })
          }
          if (this.needsUnlock) {
            this.passwordField()
          }
          TextArea({ text: this.inputText, placeholder: '订阅链接或配置内容' })
            .id('hdy-add-content')
            .height(134)
            .barState(BarState.Off)
            .enableAutoFill(false)
            .borderRadius(14)
            .padding(14)
            .backgroundColor($r('app.color.ui_surface'))
            .onChange((text: string): void => this.editContent(text))
        }
        .width('100%')
      }
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
      .width('100%')
      .constraintSize({ maxHeight: (this.authRequired ? 338 : 204) + (this.needsUnlock ? 124 : 0) +
          (this.inputOrigin ? 134 : 0) })
      .enabled(!this.saving)
      .layoutWeight(1)
      // A security control must remain fully visible, even above the keyboard.
      Row({ space: 12 }) {
        PasteButton({ icon: PasteIconStyle.LINES, text: PasteDescription.PASTE, buttonType: ButtonType.Capsule })
          .iconSize(20).fontSize(16).textIconSpace(6)
          .fontColor($r('app.color.ui_accent')).iconColor($r('app.color.ui_accent'))
          .backgroundColor($r('app.color.ui_container'))
          .height(48).padding({ left: 18, right: 18 })
          .enabled(!this.saving && !this.pasting)
          .onClick((_event: ClickEvent, result: PasteButtonOnClickResult, error?: BusinessError<void>): void => {
            this.pasteClicked(result, error?.code ?? 0);
          })
        Button(this.pasting ? '正在粘贴…' : (this.needsUnlock ? '解锁并添加' : '添加'))
          .id('hdy-add-save')
          .layoutWeight(1)
          .height(48).fontSize(16)
          .fontColor($r('app.color.ui_control'))
          .backgroundColor($r('app.color.ui_accent'))
          .enabled(this.inputText.trim().length > 0 && (!this.needsUnlock || !!this.unlockPassword) &&
            !this.saving && !this.pasting)
          .onClick((): void => { this.importCurrent(); })
      }
      .width('100%')
      .flexShrink(0)
    }
    .width('100%')
    .layoutWeight(1)
  }

  @Builder
  filePreview() {
    List({ space: 6 }) {
      ForEach(this.files, (file: ProfileInput, index: number) => {
        ListItem() {
          Row({ space: 12 }) {
            SymbolGlyph($r('sys.symbol.doc_text')).fontSize('22vp').fontColor([$r('app.color.ui_accent')])
            Column({ space: 3 }) {
              Text(importLabel(file.fileName || file.name, index)).fontColor($r('app.color.ui_text')).fontSize(16)
                .privacySensitive(true)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              if (file.error) {
                Text(file.error).fontColor($r('app.color.ui_error')).fontSize(13)
              } else if (this.importOrigin(file.text)) {
                Text(this.importOrigin(file.text)).fontColor($r('app.color.ui_accent')).fontSize(14)
                  .wordBreak(WordBreak.BREAK_ALL).privacySensitive(true)
              }
            }
            .alignItems(HorizontalAlign.Start).layoutWeight(1)
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.xmark')).fontSize('15vp').fontColor([$r('app.color.ui_secondary')])
            }
            .height(44).width(44).accessibilityText('移除此项').backgroundColor(Color.Transparent)
            .enabled(!this.saving)
            .onClick((): void => {
              this.files = this.files.filter((_item: ProfileInput, i: number): boolean => i !== index);
              if (!this.files.length) {
                this.clearDraft();
              }
            })
          }
          .width('100%').padding(10).backgroundColor($r('app.color.ui_surface')).borderRadius(14)
        }
      }, (_file: ProfileInput, i: number): string => this.files.length + '-' + i)
    }
    .layoutWeight(1).scrollBar(BarState.Off).width('100%')
    Button('添加 ' + this.files.filter((file: ProfileInput): boolean => !file.error).length + ' 份配置')
      .id('hdy-add-files').height(48).width('100%').enabled(!this.saving && this.files.some((f: ProfileInput): boolean => !f.error))
      .backgroundColor($r('app.color.ui_accent')).fontColor($r('app.color.ui_control'))
      .onClick((): void => { this.importCurrent(); })
  }

  @Builder
  profilesList() {
    List({ space: 10 }) {
      ForEach(displayProfiles(this.profiles, this.order), (profile: VpnProfile) => {
        ListItem() {
          HdyProfileCard({
            profile: profile, active: this.profiles[0].id === profile.id, busy: this.saving,
            refreshing: this.refreshingId === profile.id,
            outcome: this.outcomeId === profile.id ? this.outcome : 0,
            onSelect: (): void => this.selectProfile(profile, profile.selected),
            onRefresh: (): void => this.refreshProfile(profile.id),
            onRemove: (): void => this.removeProfile(profile.id),
            onPin: (): void => this.pinProfile(profile),
            onCopy: (): void => {
              this.apply(async (): Promise<void> => {
                await this.store?.duplicate(profile.id);
                this.toast('已创建副本');
              }, 'copy');
            },
            onEdit: (): void => this.editProfile(profile, false),
            onShare: (): void => this.editProfile(profile, true)
          })
        }
      }, (p: VpnProfile): string => p.id + '-' + p.updatedAt + '-' + p.pinned + '-' + (p.lastAttempt ?? 0) + '-' +
        (p.intervalHours ?? 0) + '-' + (p.hasAuth ?? false) + '-' + p.name)
    }
    .scrollBar(BarState.Off).width('100%').layoutWeight(1)
    if (this.batchRows.length || this.batchRunning) {
      Row({ space: 8 }) {
        if (this.batchRunning) {
          LoadingProgress().color($r('app.color.ui_accent')).width(20).height(20)
        }
        Text(updateSummary(this.batchRows)).fontSize(14).fontColor($r('app.color.ui_secondary')).layoutWeight(1)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize('16vp').fontColor([$r('app.color.ui_secondary')])
      }
      .width('100%').constraintSize({ minHeight: 44 }).padding({ left: 10, right: 10 }).id('hdy-update-report')
      .onClick((): void => { this.panel = HdyPanel.Updates; })
    }
    Row({ space: 10 }) {
      Button({ type: ButtonType.Capsule }) {
        actionLabel($r('sys.symbol.sort'), '排序', $r('app.color.ui_accent'), false)
      }
      .id('hdy-profiles-sort').accessibilityText('排序')
      .layoutWeight(2).height(48).backgroundColor($r('app.color.ui_container'))
      .bindMenu(this.sortProfiles())
      Button({ type: ButtonType.Capsule }) {
        actionLabel($r('sys.symbol.arrow_clockwise'), '更新全部订阅', $r('app.color.ui_control'), false)
      }
      .id('hdy-update-all').accessibilityText('更新全部订阅')
      .layoutWeight(3).height(48).backgroundColor($r('app.color.ui_accent'))
      .enabled(!this.saving && this.profiles.some((p: VpnProfile): boolean => p.remote))
      .onClick((): void => { this.batchUpdate(this.profiles); })
    }
    .width('100%').constraintSize({ maxWidth: 420 }).alignSelf(ItemAlign.Center)
  }

  @Builder
  sortProfiles() {
    Menu() {
      MenuItem({ content: '最新更新在前' }).selected(this.order === 'newest').selectIcon(true)
        .onClick((): void => { this.order = 'newest'; })
      MenuItem({ content: '最早更新在前' }).selected(this.order === 'oldest').selectIcon(true)
        .onClick((): void => { this.order = 'oldest'; })
      MenuItem({ content: '名称 A → Z' }).selected(this.order === 'az').selectIcon(true)
        .onClick((): void => { this.order = 'az'; })
      MenuItem({ content: '名称 Z → A' }).selected(this.order === 'za').selectIcon(true)
        .onClick((): void => { this.order = 'za'; })
      MenuItem({ content: '最近使用' }).selected(this.order === 'recent').selectIcon(true)
        .onClick((): void => { this.order = 'recent'; })
    }
  }

  // Progress replaces the array on each response. A builder argument would
  // retain the initial snapshot until the sheet is opened again.
  @Builder
  resultList(importing: boolean) {
    Text(updateSummary(importing ? this.importRows : this.batchRows, importing))
      .fontSize(16).fontColor($r('app.color.ui_text'))
      .id(importing ? 'hdy-import-summary' : 'hdy-update-summary')
    if (!importing) {
      Progress({ value: this.batchRows.filter((item: UpdateRow): boolean => !!item.result).length,
        total: Math.max(1, this.batchRows.length), type: ProgressType.Linear })
        .width('100%').color($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_divider'))
    }
    List({ space: 8 }) {
      ForEach(importing ? this.importRows : this.batchRows, (item: UpdateRow) => {
        ListItem() {
          Row({ space: 14 }) {
            Column({ space: 5 }) {
              Text(item.name).fontSize(16).fontColor($r('app.color.ui_text')).maxLines(1)
                .privacySensitive(true)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .ellipsisMode(EllipsisMode.CENTER)
              Text(item.result || (this.refreshingId === item.id ? '正在更新' : (this.batchRunning ? '等待更新' : '未更新')))
                .fontSize(13).fontColor(item.failed ? $r('app.color.ui_error') : $r('app.color.ui_secondary'))
            }
            .layoutWeight(1).alignItems(HorizontalAlign.Start)
            if (importing && item.challenge) {
              Button(item.challenge === 'unlock' ? '解锁' : '认证').height(44).fontSize(15)
                .id('hdy-auth-' + item.id).enabled(!this.saving)
                .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
                .onClick((): void => this.beginFileAuth(item))
            } else if (this.refreshingId === item.id) {
              LoadingProgress().width(24).height(24).color($r('app.color.ui_accent'))
            } else if (item.result) {
              SymbolGlyph(item.failed ? $r('sys.symbol.xmark_circle_fill') :
                (item.skipped ? $r('sys.symbol.info_circle') : $r('sys.symbol.checkmark_circle_fill')))
                .fontSize('22vp').fontColor([item.failed ? $r('app.color.ui_error') : $r('app.color.ui_accent')])
                .id((importing ? 'hdy-import-' : 'hdy-update-') + (item.failed ? 'failed' : (item.skipped ? 'partial' : 'ok')))
            }
          }
          .width('100%').padding(14).backgroundColor($r('app.color.ui_surface')).borderRadius(14)
        }
      }, (item: UpdateRow): string => item.id + '-' + item.result + '-' + (item.challenge ?? ''))
    }
    .width('100%').layoutWeight(1).scrollBar(BarState.Off)
  }

  @Builder
  pruneList() {
    Text('连续更新失败至少 3 天，已排除当前订阅和链式代理。')
      .fontSize(14).fontColor($r('app.color.ui_secondary')).width('100%')
    List({ space: 6 }) {
      ForEach(this.staleProfiles(), (profile: VpnProfile, i: number) => {
        ListItem() {
          Row({ space: 12 }) {
            Checkbox().select(this.pruneIds.includes(profile.id)).hitTestBehavior(HitTestMode.None)
              .selectedColor($r('app.color.ui_accent'))
            Text(profile.name).fontSize(16).fontColor($r('app.color.ui_text')).layoutWeight(1)
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).privacySensitive(true)
          }.width('100%').constraintSize({ minHeight: 56 }).padding(12)
          .backgroundColor($r('app.color.ui_surface')).borderRadius(16)
          .accessibilityGroup(true).accessibilitySelected(this.pruneIds.includes(profile.id)).id('hdy-stale-' + i)
          .onClick((): void => {
            this.pruneIds = this.pruneIds.includes(profile.id) ? this.pruneIds.filter(id => id !== profile.id) :
              this.pruneIds.concat(profile.id);
          })
        }
      }, (p: VpnProfile): string => p.id)
    }.width('100%').layoutWeight(1).scrollBar(BarState.Off).enabled(!this.saving)
    Row({ space: 10 }) {
      Button('取消').layoutWeight(1).height(48).enabled(!this.saving)
        .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
        .onClick((): void => { this.pruning = false; this.pruneIds = []; })
      Button('删除所选（' + this.pruneIds.length + '）').layoutWeight(1).height(48).fontSize(15)
        .id('hdy-remove-stale').enabled(!this.saving && !!this.pruneIds.length)
        .backgroundColor($r('app.color.ui_error')).fontColor(Color.White).onClick((): void => this.clearStale())
    }.width('100%')
  }

  @Builder
  updateReport() {
    this.resultList(false)
    if (!this.batchRunning && this.staleProfiles().length) {
      Button('清理长期失败的订阅').id('hdy-clear-stale')
        .backgroundColor(Color.Transparent).fontColor($r('app.color.ui_error')).onClick((): void => {
          this.pruneIds = [];
          this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseOut }, (): void => { this.pruning = true; });
        })
    }
    Row({ space: 10 }) {
      Button(this.batchRunning ? '收起' : '完成')
        .layoutWeight(1).height(48).fontSize(16).id('hdy-update-done').fontColor($r('app.color.ui_accent'))
        .backgroundColor($r('app.color.ui_container')).onClick((): void => {
          if (this.batchRunning) {
            this.showBatch = true;
            this.sheetVisible = false;
          } else {
            this.showBatch = false;
            this.panel = HdyPanel.Profiles;
          }
        })
      if (!this.batchRunning && this.failedProfiles().length) {
        Button('重试失败项').id('hdy-update-retry').layoutWeight(1).height(48).fontSize(16)
          .padding({ left: 10, right: 10 }).labelStyle({ maxLines: 1, minFontSize: 12, maxFontSize: 16 })
          .backgroundColor($r('app.color.ui_accent')).fontColor($r('app.color.ui_control'))
          .onClick((): void => { this.batchUpdate(this.failedProfiles()); })
      }
    }
    .width('100%')
  }

  private panelHeight(): string {
    const bottom = Math.max(16, this.insetBottom);
    if (this.panel === HdyPanel.Add) {
      // Allow the keyboard to lift a short form. Leave only the field list
      // scrollable when the keyboard and the whole form cannot fit together.
      const notice = this.issue ? (this.issue.includes('\n') ? 108 : 60) : 0;
      if (this.authRow) {
        return (274 + (this.authRequired ? 120 : 0) + (this.needsUnlock ? 124 : 0) +
          this.keyboard + bottom + notice) + 'vp';
      }
      if (this.importRows.length) {
        return this.importRows.length > 3 ? '76%' : (184 + bottom + this.importRows.length * 112) + 'vp';
      }
      if (this.files.length) {
        return this.files.length > 4 ? '76%' : (150 + bottom + this.files.length * 76 + notice) + 'vp';
      }
      if (this.manual) {
        if (this.creatingNode) {
          return '95%';
        }
        return ((this.unlockRefresh ? 290 : 358 + (this.needsUnlock ? 124 : 0)) +
          bottom + this.keyboard + (this.authRequired ? 128 : 0) + (this.inputOrigin ? 134 : 0) + notice) + 'vp';
      }
      return this.freeExpanded ? '65%' : (228 + bottom + notice) + 'vp';
    }
    if (this.panel === HdyPanel.Profiles) {
      if (this.profiles.length < 3) {
        const cards = this.profiles.reduce((height: number, profile: VpnProfile): number =>
          height + (profile.total > 0 ? 108 : 80) + (profile.lastFailure ? 36 : 0), 0);
        return (150 + bottom + cards + (this.batchRunning || this.batchRows.length ? 56 : 0)) + 'vp';
      }
      return '68%';
    }
    if (this.panel === HdyPanel.Health) {
      return '64%';
    }
    return this.panel === HdyPanel.Quick ? '64%' : (this.panel === HdyPanel.Details ? '95%' : '76%');
  }

  private dismissPanel(action: DismissSheetAction): void {
    if (this.panel === HdyPanel.Nodes && (this.nodeGroup === 'hop' ? this.hopController : this.nodesController).back()) {
      return;
    }
    if (this.saving && !this.batchRunning) {
      return;
    }
    if (this.panel === HdyPanel.Details || (this.panel === HdyPanel.Add && this.creatingNode)) {
      this.detailsController.back();
    } else if (this.panel === HdyPanel.Info && this.fromList) {
      this.returnToNodes();
    } else if (this.panel === HdyPanel.Updates) {
      if (this.pruning) {
        this.pruning = false;
        this.pruneIds = [];
      } else {
        this.panel = HdyPanel.Profiles;
      }
    } else if (this.panel === HdyPanel.Add && this.authRow) {
      this.endFileAuth();
    } else {
      action.dismiss();
    }
  }

  private fullPanel(): boolean {
    return USE_FLAT_PANELS || this.panel === HdyPanel.Nodes || this.panel === HdyPanel.Info || this.panel === HdyPanel.Logs ||
      this.panel === HdyPanel.Details;
  }

  private returnToNodes(): void {
    const group = this.nodeGroup;
    this.showPanel(HdyPanel.Nodes);
    if (group === 'hop' && this.hopProfile()) {
      this.switchGroup('hop');
    } else if (group.startsWith('rule:') && routeFilters(this.config).includes(group.slice(5))) {
      this.switchGroup(group);
    }
  }

  private groupTitle(): string {
    if (this.nodeGroup === 'hop') {
      return this.hopProfile()?.name ?? '节点组不可用';
    }
    if (this.nodeGroup.startsWith('rule:')) {
      return parseProxyExpression(this.nodeGroup.slice(5)).text;
    }
    return this.panelTitle();
  }

  private switchGroup(group: string): void {
    if (this.hopBusy || this.switching !== -2 || this.saving || this.writing) {
      return;
    }
    this.getUIContext().animateTo({ duration: 205, curve: Curve.EaseOut }, (): void => {
      this.nodeGroup = group;
    });
    if (group === 'hop') {
      if (!this.hopCatalog.types.length) {
        this.loadHopCatalog();
      }
      this.updateHop();
    }
  }

  @Builder
  groupMenu() {
    Menu() {
      MenuItem({ content: '主节点' }).id('hdy-gr-main')
        .selected(this.nodeGroup === '').selectIcon(true).onClick((): void => this.switchGroup(''))
      if (this.config.chainGroup) {
        MenuItem({ content: this.config.chainStatus === 'unblocker' ? '前置代理' : '落地代理' })
          .id('hdy-gr-hop').selected(this.nodeGroup === 'hop').selectIcon(true)
          .onClick((): void => this.switchGroup('hop'))
      }
      ForEach(routeFilters(this.config), (filter: string, index: number) => {
        MenuItem({ content: parseProxyExpression(filter).text }).id('hdy-gr-rule-' + index)
          .selected(this.nodeGroup === 'rule:' + filter).selectIcon(true)
          .onClick((): void => this.switchGroup('rule:' + filter))
      }, (filter: string): string => filter)
    }
  }

  @Builder
  editSheet() {
    Column({ space: 12 }) {
      if (this.panel !== HdyPanel.Quick && this.panel !== HdyPanel.Details && !this.creatingNode) {
        Row({ space: 10 }) {
          if (this.panel === HdyPanel.Info && this.fromList) {
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.arrow_left')).fontSize('21vp').fontColor([$r('app.color.ui_text')])
            }.height(44).width(44).backgroundColor(Color.Transparent).id('hdy-info-back').accessibilityText('返回')
            .onClick((): void => this.returnToNodes())
          }
          if (this.panel === HdyPanel.Add && this.manual) {
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.arrow_left')).fontSize('21vp').fontColor([$r('app.color.ui_text')])
            }
            .height(44).width(44).backgroundColor(Color.Transparent).id('hdy-import-back').accessibilityText('返回')
            .enabled(!this.saving).onClick((): void => this.leaveNodeForm())
          }
          Text(this.panel === HdyPanel.Nodes ? this.groupTitle() : this.panelTitle())
            .layoutWeight(1)
            .maxLines(1).minFontSize(17).maxFontSize(25)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.ui_text'))
          if (this.panel === HdyPanel.Nodes && (this.config.chainGroup || routeFilters(this.config).length > 0)) {
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.chevron_down')).fontSize('17vp').fontColor([$r('app.color.ui_accent')])
            }.width(44).height(44).backgroundColor($r('app.color.ui_surface')).systemMaterial(this.nodeSurface)
            .id('hdy-node-groups').accessibilityText('切换节点组').bindMenu(this.groupMenu)
          }
          if (this.panel === HdyPanel.Profiles) {
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.plus')).fontSize('23vp').fontColor([$r('app.color.ui_accent')])
            }
            .height(44).width(44).backgroundColor(Color.Transparent).id('hdy-profiles-add')
            .enabled(!this.saving).accessibilityText(this.text('添加配置文件', 'Add profile'))
            .onClick((): void => this.showPanel(HdyPanel.Add))
          }
          if ((this.saving && !this.refreshingId) || this.picking || this.pasting) {
            LoadingProgress().color($r('app.color.ui_accent')).width(28).height(28)
          }
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.xmark')).fontSize('19vp').fontColor([$r('app.color.ui_secondary')])
          }
          .height(44)
          .width(44)
          .id('hdy-close')
          .accessibilityText('关闭')
          .backgroundColor(Color.Transparent)
          .enabled(!this.saving || this.batchRunning)
          .onClick((): void => {
            this.sheetVisible = false;
          })
        }
        .width('100%')
      }
      if (this.requestStatus) {
        this.downloadBar()
      }
      if (this.issue.length > 0) {
        Text(this.issue)
          .fontSize(15)
          .width('100%')
          .fontColor($r('app.color.ui_error'))
      }
      if (this.panel === HdyPanel.Logs) {
        HdyLog({
          reportConfig: (): string => JSON.stringify({
            connected: this.vpnStatus === VpnState.Connected, ipv6: this.config.ipv6,
            guard: !!this.config.killSwitch, fakeDNS: !!this.config.fakeDns, splitDNS: !!this.config.splitDns,
            perApp: this.config.appMode !== 'all', hasRules: this.config.rules.length > 0,
            chained: this.config.chainStatus !== 'off'
          }),
          events: this.events, connected: this.vpnStatus === VpnState.Connected, foreground: this.visible,
          incidentVersion: this.incidentVersion, incidents: (): SessionEvent[] => this.controller.incidents.rows,
          onCapacity: (n: number): void => { this.logCapacity = n; this.events = this.events.slice(0, n); },
          onToast: (message: string): void => this.toast(message),
          onCheck: (): void => {
            this.record('重新检查隧道');
            this.controller.recheck();
          },
          onClear: (): void => {
            this.controller.incidents.clear();
            this.incidentVersion++;
            this.events = [];
          }
        })
          .layoutWeight(1)
      } else if (this.panel === HdyPanel.Add || (this.profiles.length === 0 && this.panel !== HdyPanel.Quick)) {
        if (this.authRow) {
          this.fileAuthForm()
        } else if (this.importRows.length) {
          this.resultList(true)
          Button('完成').id('hdy-import-done').width('100%').height(48).fontSize(16)
            .fontColor($r('app.color.ui_control')).backgroundColor($r('app.color.ui_accent'))
            .enabled(!this.saving)
            .onClick((): void => { this.sheetVisible = false; })
        } else if (this.files.length) {
          this.filePreview()
        } else if (this.manual) {
          this.addForm()
        } else {
          HdyImportOptions({
            busy: this.saving || this.pasting || this.picking,
            region: this.config.routeRegion ?? 'cn',
            onAction: (item: string): void => { this.chooseImport(item); },
            onPaste: (result: PasteButtonOnClickResult, code: number): void => this.pasteClicked(result, code),
            onFree: (item: FreeEntry): void => this.addFree(item),
            onExpand: (expanded: boolean): void => { this.freeExpanded = expanded; }
          }).layoutWeight(1)
        }
      } else if (this.panel === HdyPanel.Details) {
        ForEach([this.detailProfile()], (selected: VpnProfile) => {
        HdyProfileDetails({
          profile: this.detailProfile(), shareFirst: this.shareFirst, busy: this.saving,
          shareTag: this.shareTag, editLocalFirst: this.editLocalFirst,
          onLocal: (name: string, body: string): void => this.saveNodeCopy(selected, name, body),
          controller: this.detailsController,
          onKeep: (profile: VpnProfile, value: KeepTop): Promise<boolean> => this.saveKeep(profile, value),
          onUnlock: (password: string): void => this.unlockSaved(password),
          onBack: (): void => this.backToProfiles(),
          onSave: (name: string, content: string, hours: number, auth?: ProfileAuth,
            filter?: ProfileFilter, hints?: string[]): Promise<boolean> => this.saveDetail(name, content, hours, auth, filter, hints),
          onRemove: (): void => this.removeProfile(this.detailId)
        }).layoutWeight(1)
        }, (active: VpnProfile): string => active.id)
      } else if (this.panel === HdyPanel.Updates) {
        if (this.pruning) {
          this.pruneList()
        } else {
          this.updateReport()
        }
      } else if (this.panel === HdyPanel.Profiles) {
        this.profilesList()
      } else if (this.panel === HdyPanel.Health && this.profiles.length) {
        HdyHealth({
          profile: this.profiles[0], config: this.config, current: this.member(), view: this.nodeView,
          groupLabel: this.config.chainGroup ? this.hopName() : '',
          online: this.vpnStatus === VpnState.Connected, foreground: this.visible, problem: this.vpnDetail,
          busy: this.switching !== -2 || this.saving,
          onCheck: (): void => {
            if (!this.nodeView.testing) {
              this.controller.recheck();
            }
            this.nodeAction(this.nodeView.testing ? 'cancel' : 'test', -1);
          },
          onChain: (open: boolean): void => this.changeHop(open),
          onRegion: (region: string): void => { this.changeRegion(region); },
          onFast: (): void => { this.sheetVisible = false; this.chooseGoal('lowest'); },
          onNodes: (): void => this.showPanel(HdyPanel.Nodes),
          request: (op: string, index: number): Promise<InfoReply> => this.inspect(op, index)
        }).layoutWeight(1)
      } else if (this.panel === HdyPanel.Info && this.profiles.length) {
        if (this.infoSecondary && this.hopProfile()) {
          HdyNodeInfo({ profile: this.hopProfile()!, index: this.infoIndex, view: this.secondaryView(),
            online: this.vpnStatus === VpnState.Connected, foreground: this.visible, label: '最低延迟',
            secondary: true, isExit: this.isHopExit(),
            action: (op: string, index: number, plan?: SpeedPlan): void => {
              this.hopAction(op === 'test' ? 'chainTest' : (op === 'speed' ? 'chainSpeed' : 'chainClearSpeed'), index, plan);
            },
            request: (op: string, index: number, sites: string[]): Promise<InfoReply> => this.inspect(op, index, sites, true)
          }).layoutWeight(1)
        } else if (!this.infoSecondary) {
          HdyNodeInfo({
            profile: this.profiles[0], index: this.infoIndex, view: this.nodeView, online: this.vpnStatus === VpnState.Connected,
            foreground: this.visible, label: autoModeLabel(this.config), selectServices: this.leakTest,
            action: (op: string, index: number, plan?: SpeedPlan): void => { this.nodeAction(op, index, plan); },
            request: (op: string, index: number, sites: string[]): Promise<InfoReply> => this.inspect(op, index, sites)
          }).layoutWeight(1)
        }
      } else if (this.panel === HdyPanel.Nodes && this.nodeGroup === 'hop') {
        if (this.hopProfile()) {
          HdyChainNodes({ controller: this.hopController, onInfo: (index: number): void => this.showInfo(index, true),
            types: this.hopCatalog.types, warnings: this.hopCatalog.warnings,
            profile: this.hopProfile()!, view: this.hopState, selected: this.config.chainNode ?? AUTO_NODE,
            online: this.vpnStatus === VpnState.Connected, busy: this.hopBusy || this.nodeView.testing || this.writing,
            onAction: (op: string, index: number, plan?: SpeedPlan): void => { this.hopAction(op, index, plan); } })
            .layoutWeight(1).transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ x: 12 })))
        } else {
          Text('请选择另一份配置文件').fontColor($r('app.color.ui_secondary')).layoutWeight(1)
        }
      } else if (this.panel === HdyPanel.Nodes && this.nodeGroup.startsWith('rule:')) {
        ForEach([this.nodeGroup.slice(5)], (filter: string) => {
          HdyRuleGroup({ config: this.config, profile: this.profiles[0], filter: filter,
            view: this.nodeView, warnings: this.catalog.warnings,
            onInfo: (index: number): void => this.showInfo(index),
            onTest: (op: string, index: number, plan?: SpeedPlan): void => { this.nodeAction(op, index, plan); },
            onCommit: async (next: AppSettings): Promise<void> => {
              if (await this.persistSettings(next)) {
                this.switchGroup('');
              }
            } }).layoutWeight(1).transition(TransitionEffect.OPACITY)
        }, (filter: string): string => filter)
      } else if (this.panel === HdyPanel.Nodes) {
        HdyNodes({
          controller: this.nodesController, online: this.vpnStatus === VpnState.Connected,
          history: async (p: VpnProfile): Promise<number[]> => this.store ? this.store.nodeHistory(p) : [],
          clearHistory: async (): Promise<void> => { await this.store?.clearNodeHistory(); },
          onHistoryFailure: (): void => this.toast(this.text('未能清除节点使用记录', 'Could not clear proxy history')),
          onKeep: (profile: VpnProfile, value: KeepTop): Promise<boolean> => this.saveKeep(profile, value),
          profile: this.profiles[0],
          autoLabel: autoModeLabel(this.config), lowest: (this.config.autoMode ?? 'lowest') === 'lowest',
          protocols: this.catalog.types, warnings: this.catalog.warnings,
          flags: this.flags, info: (index: number): void => this.showInfo(index),
          view: this.nodeView,
          switching: this.switching,
          action: (op: string, index: number, plan?: SpeedPlan): void => {
            this.nodeAction(op, index, plan);
          }
        })
          .layoutWeight(1)
      } else {
        SettingsPage({
          config: this.config, profiles: this.profiles, flags: this.flags, quick: true,
          excluded: this.nodeView.excluded ?? [],
          connected: this.vpnStatus === VpnState.Connected,
          section: $quickSection, motion: this.motion, routeLink: this.routeLink, cardView: this.cardView,
          onClose: (): void => { this.sheetVisible = false; },
          onRulesUpdated: (): void => this.rulesUpdated(),
          onSave: (value: AppSettings, identity?: SubscriptionIdentity): Promise<boolean> => this.persistSettings(value, identity),
          onProfiles: (): void => this.showPanel(HdyPanel.Profiles),
          onNodes: (): void => this.showPanel(HdyPanel.Nodes)
        })
          .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
    .padding({ top: 8, bottom: Math.max(16, this.insetBottom),
      left: this.insetLeft + 20, right: this.insetRight + 20 })
    .alignItems(HorizontalAlign.Start)
    .backgroundColor(this.config.theme === 'black' ? Color.Black : $r('app.color.ui_background'))
  }

  @Builder
  hdyHeader() {
    Row({ space: 8 }) {
      if (this.tab === 0) {
        Image($r('app.media.hdy_logo'))
          .width(24)
          .height(24)
          .fillColor(this.config.theme === 'black' ? $r('app.color.ui_accent') : '#455FE9')
          .accessibilityLevel('no')
        Text('Hiddify')
          .fontSize(22)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.config.theme === 'black' ? Color.White : $r('app.color.ui_text'))
        if (this.versionName.length > 0) {
          Text(this.versionName)
            .padding({ left: 5, right: 5, top: 2, bottom: 2 })
            .borderRadius(4)
            .backgroundColor($r('app.color.ui_selected'))
            .fontColor($r('app.color.ui_text'))
            .fontSize(12)
            .maxFontScale(1.3)
        }
      } else {
        Text(this.text('设置', 'Settings'))
          .fontSize(22)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.ui_text'))
      }
      Row().layoutWeight(1)
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.lock_shield')).fontColor([$r('app.color.ui_accent')]).fontSize('22vp')
      }
      .width(44).height(44).backgroundColor(Color.Transparent)
      .id('hdy-leak').accessibilityText(this.text('泄漏检查', 'Leak check'))
      .onClick((): void => {
        this.getUIContext().animateTo({ duration: 230, curve: Curve.EaseOut }, (): void => {
          this.networkPage = false;
          this.leakTest = true;
        });
      })
      if (this.vpnStatus === VpnState.Connected) {
        Button({ type: ButtonType.Circle }) {
          Row() {
            SymbolGlyph($r('sys.symbol.arrow_up')).fontColor([$r('app.color.ui_accent')]).fontSize('17vp')
            SymbolGlyph($r('sys.symbol.arrow_down')).fontColor([$r('app.color.ui_accent')]).fontSize('17vp')
          }
        }
        .width(46).height(46).backgroundColor(Color.Transparent)
        .id('hdy-connections').accessibilityText(this.text('活动连接', 'Connections'))
        .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.8, y: 0.8 })))
        .onClick((): void => { this.connections = true; })
      }
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.plus'))
          .fontColor([$r('app.color.ui_accent')])
          .fontSize('23vp')
      }
      .width(48)
      .height(48)
      .backgroundColor(Color.Transparent)
      .id('hdy-add-profile')
      .enabled(this.storesReady)
      .accessibilityText('添加配置文件')
      .onClick((): void => this.showPanel(HdyPanel.Add))
    }
    .width('100%')
    .constraintSize({ minHeight: 64 })
    .padding({ left: 16, right: 8 })
  }

  @Builder
  goalMenu() {
    Menu() {
      ForEach(AUTO_MODES, (mode: string) => {
        MenuItem({ content: localizedMode(MODE_LABELS[mode], this.language) })
          .selected(this.profiles[0]?.selected === AUTO_NODE && (this.config.autoMode ?? 'lowest') === mode)
          .selectIcon(true).id('hdy-goal-' + mode)
          .onClick((): void => this.chooseGoal(mode))
      }, (mode: string): string => mode)
      MenuItem({ content: this.text('自动选择设置', 'Auto selection settings') }).id('hdy-goal-settings')
        .onClick((): void => this.openSetting('auto'))
    }
  }

  private homeDelay(): number {
    return this.nodeView.values.delays[this.member()] ?? 0;
  }

  private canRecoverNode(): boolean {
    return this.homeDelay() === -1 && bestNode(this.readyDelays()) >= 0 &&
      (this.profiles[0].selected !== AUTO_NODE || this.config.autoMode !== 'lowest');
  }

  private readyDelays(): number[] {
    return eligibleDelays(this.nodeView.values.delays, this.nodeView.sleeping, this.nodeView.excluded);
  }

  private checksFailed(view: NodeView): boolean {
    return failedChecks(view.freshDelays, this.profiles[0]?.nodes.length ?? 0, view.testing, view.sleeping, view.excluded);
  }

  @Builder
  healthControls() {
    Row({ space: 4 }) {
      Button({ type: ButtonType.Capsule }) {
        Row({ space: 5 }) {
          if (this.homeDelay() === -2) {
            LoadingProgress().color($r('app.color.ui_accent')).width(18).height(18)
          } else {
            SymbolGlyph($r('sys.symbol.bolt_fill')).fontSize('15vp').fontColor([$r('app.color.ui_accent')])
          }
          Text(this.canRecoverNode() ? this.text('切换到最快节点', 'Switch to fastest') :
            localizedMode(statusDelay(this.homeDelay(), true), this.language))
            .fontSize(14).fontWeight(FontWeight.Medium).maxLines(1)
            .fontColor(this.homeDelay() === -1 && !this.canRecoverNode() ? $r('app.color.ui_error') : $r('app.color.ui_text'))
        }
      }.height(44).padding({ left: 10, right: 10 }).id('hdy-home-ping')
      .backgroundColor(Color.Transparent).enabled(!this.nodeView.testing && this.switching === -2)
      .onClick((): void => {
        if (this.canRecoverNode()) {
          this.chooseGoal('lowest');
        } else {
          this.nodeAction('test', this.member());
        }
      })
      Divider().vertical(true).height(16).color($r('app.color.ui_divider'))
      Button({ type: ButtonType.Capsule }) {
        Row({ space: 5 }) {
          SymbolGlyph($r('sys.symbol.network_acceleration')).fontSize('17vp').fontColor([$r('app.color.ui_accent')])
          Text(this.text('连接健康', 'Connection health')).fontSize(14).fontColor($r('app.color.ui_text'))
        }
      }.height(44).padding({ left: 10, right: 10 }).id('hdy-health')
      .backgroundColor(Color.Transparent).onClick((): void => this.showPanel(HdyPanel.Health))
    }.borderRadius(24).backgroundColor(this.nodeSurface ? Color.Transparent : $r('app.color.ui_surface'))
    .systemMaterial(this.nodeSurface).transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 8 })))
  }

  @Builder
  connection() {
    Column({ space: 12 }) {
      HdyConnectionButton({
        motion: this.motion && this.tab === 0 && !this.sheetVisible,
        protectedMode: !!this.config.killSwitch && this.vpnStatus !== VpnState.Unconfirmed,
        hold: this.shouldHold(),
        status: this.vpnStatus,
        ready: this.coreStatus !== HdyCoreState.Loading,
        upLight: this.upLight,
        downLight: this.downLight,
        actionName: this.shouldHold() ? this.text('长按断开并解除保护', 'Hold to disconnect and disable protection') :
          this.vpnStatus === VpnState.Connected ? this.text('断开连接', 'Disconnect') :
          (this.vpnStatus === VpnState.Starting ? this.text('取消连接', 'Cancel connection') : this.statusText()),
        onHoldHint: (): void => this.toast(this.text('长按 1.5 秒断开 VPN 并解除保护',
          'Hold for 1.5 seconds to disconnect and disable the kill switch')),
        onToggle: (): void => {
          this.toggleVpn();
        }
      })
      Text(this.statusText())
        .id('hdy-status-' + this.vpnStatus)
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.ui_text'))
        .textAlign(TextAlign.Center)
      if (this.profiles.length && this.vpnStatus === VpnState.Connected) {
        this.healthControls()
      } else if (this.profiles.length && this.config.killSwitch && this.config.killSwitchHold !== false) {
        // The middle column is vertically centred between the profile and
        // the node. Retain the controls' slot through a protected hold.
        Column().height(44).accessibilityLevel('no').hitTestBehavior(HitTestMode.None)
      }
      if (this.config.serviceMode === 'proxy' || this.config.allowConnectionFromLan || this.config.localProxyInVpn) {
        Button(this.config.serviceMode === 'proxy' ? this.text('手动设置代理', 'Set proxy manually') : this.text('代理连接信息', 'Proxy details'))
          .fontSize(15).height(44).fontColor($r('app.color.ui_accent')).id('hdy-home-proxy')
          .backgroundColor($r('app.color.ui_container')).systemMaterial(this.nodeSurface)
          .onClick((): void => this.openSetting(this.config.allowConnectionFromLan ? 'proxyLan' : 'proxyLocal'))
      }
      if (!this.vpnDetail && this.checksFailed(this.nodeView) && (this.vpnStatus === VpnState.Connected ||
        this.vpnStatus === VpnState.Idle)) {
        Text(this.text('节点测速暂未通过，点此重测', 'Latency checks failed. Retest')).fontSize(14)
          .fontColor($r('app.color.ui_secondary'))
          .constraintSize({ minHeight: 44 }).id('hdy-no-available')
          .onClick((): void => { this.nodeAction('test', -1); })
      }
      if (this.vpnDetail.length > 0 || this.coreStatus === HdyCoreState.Failed) {
        Text(this.vpnDetail || this.text('核心启动失败', 'Could not start the core'))
          .fontSize(14)
          .textAlign(TextAlign.Center)
          .fontColor($r('app.color.ui_error'))
          .padding({ left: 24, right: 24 })
        if (this.allowSeparateStores && this.vpnStatus === VpnState.Idle) {
          Button(this.text('另建加密库', 'Create separate databases')).id('hdy-separate-stores').height(46)
            .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_container'))
            .onClick((): void => this.confirmSeparateStores())
        }
        if (this.vpnStatus === VpnState.Connected) {
          Button(this.text('重新检查', 'Check again'))
            .height(44).fontSize(15).padding({ left: 16, right: 16 })
            .fontColor($r('app.color.ui_accent'))
            .backgroundColor($r('app.color.ui_container'))
            .onClick((): void => this.controller.recheck())
        } else if (this.vpnStatus === VpnState.Blocked) {
          Button('重新连接')
            .id('hdy-guard-retry')
            .height(44).fontSize(15).padding({ left: 16, right: 16 })
            .fontColor($r('app.color.ui_accent'))
            .backgroundColor($r('app.color.ui_container'))
            .onClick((): void => this.controller.reload(true))
        }
      }
    }
    .width('100%')
    .padding({ top: 32, bottom: 32 })
  }

  @Builder
  homeGoal() {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph($r('sys.symbol.wand_and_stars')).fontSize('20vp').fontColor([$r('app.color.ui_accent')])
    }
    .width(44).height(44).backgroundColor(Color.Transparent).id('hdy-home-goal')
    .accessibilityText(this.text('自动选择策略', 'Selection strategy')).bindMenu(this.goalMenu)
  }

  private isHopExit(): boolean {
    return !!this.config.chainGroup && this.config.chainStatus === 'extra_security';
  }

  private displayHop(): string {
    if (!this.hopProfile()) {
      return this.text('节点组不可用', 'Group unavailable');
    }
    if (this.config.chainNode === AUTO_NODE &&
      (this.vpnStatus !== VpnState.Connected || this.hopState.active < 0)) {
      return this.text('自动选择', 'Auto');
    }
    return nodeLabel(this.hopName());
  }

  private homeMember(): number {
    if (!this.isHopExit()) {
      return this.member();
    }
    const hop = this.hopProfile();
    if (!hop) {
      return -1;
    }
    return this.vpnStatus === VpnState.Connected && this.hopState.active >= 0 ?
      this.hopState.active : hop.nodes.indexOf(this.config.chainNode ?? '');
  }

  private secondaryView(): NodeView {
    return { active: this.hopState.active, testing: this.hopState.testing || this.hopBusy || this.nodeView.testing,
      values: { delays: this.hopState.delays, uploads: this.hopState.uploads ?? [], downloads: this.hopState.downloads ?? [] } };
  }

  private homeNodeAction(speed: boolean): void {
    const index = this.homeMember();
    const hop = this.isHopExit();
    if (speed && index >= 0) {
      if (hop) {
        this.hopController.openSpeed = index;
      } else {
        this.nodesController.openSpeed = index;
      }
      this.showPanel(HdyPanel.Nodes);
      if (hop) {
        this.switchGroup('hop');
      }
    } else if (!hop || this.hopProfile()) {
      this.showInfo(index, hop);
    }
  }

  @Builder
  activeNode() {
    HdyHomeNode({
      name: this.isHopExit() ? this.displayHop() : this.activeName(),
      iconLabel: this.isHopExit() ? (this.homeMember() < 0 ? '' : this.hopName()) : this.activeLabel(),
      flags: flagFor(this.flags, this.isHopExit() ? -1 : this.member()),
      exitIP: this.observedMember === this.homeMember() ? this.observedExit : '',
      protocol: (this.isHopExit() ? this.hopCatalog : this.catalog).types[this.homeMember()] ?? '',
      mode: this.activeMode(),
      secondary: !this.config.chainGroup ? '' : this.isHopExit() ?
        this.text('主节点 · ', 'Main · ') + this.activeName() : this.text('前置 · ', 'First hop · ') + this.displayHop(),
      recent: this.nodeView.distributed && this.activeMode() ? this.text('最近分配', 'Last assigned') : '',
      description: this.isHopExit() ? this.text('落地节点，', 'Exit, ') + this.displayHop() : this.activeDescription(),
      infoLabel: this.text('查看节点详情', 'Proxy details'),
      speedLabel: this.text('带宽测速，长按测延迟', 'Speed test, hold to check latency'),
      online: this.vpnStatus === VpnState.Connected,
      canTest: (!this.isHopExit() || this.vpnStatus === VpnState.Connected) && this.homeMember() >= 0 &&
        !this.nodeView.testing && !this.hopState.testing,
      up: this.upBytes, down: this.downBytes, goal: (): void => { this.homeGoal(); },
      onInfo: (): void => this.homeNodeAction(false),
      onList: (): void => this.showPanel(HdyPanel.Nodes),
      onTest: (): void => this.homeNodeAction(true),
      onLatency: (): void => {
        if (this.isHopExit()) {
          this.hopAction('chainTest', this.homeMember());
        } else {
          this.nodeAction('test', this.member());
        }
      },
      onChain: (): void => this.openSetting('chain')
    })
  }

  @Builder
  home() {
    Stack() {
      Image($r('app.media.hdy_world_map'))
        .width('100%')
        .height('100%')
        .objectFit(ImageFit.Cover)
        .opacity(this.config.theme === 'black' ? 0 : this.darkMode ? 0.024 : 0.125)
        .accessibilityLevel('no')
        .hitTestBehavior(HitTestMode.None)
      Scroll() {
        Column() {
          Column() {
            if (this.profiles.length > 0) {
              HdyProfileCard({
                profile: this.profiles[0],
                main: true, upgrades: this.nodeView.upgrades?.length ?? 0,
                busy: this.saving,
                refreshing: this.refreshingId === this.profiles[0].id,
                outcome: this.outcomeId === this.profiles[0].id ? this.outcome : 0,
                canOpen: this.batchRunning,
                onSelect: (): void => this.showPanel(HdyPanel.Profiles),
                onRefresh: (): void => this.refreshProfile(this.profiles[0].id)
              })
            }
          }
          .width('100%')
          .padding({ top: 8 })
          this.connection()
          Column({ space: 16 }) {
            if (this.profiles.length > 0) {
              this.activeNode()
              Row({ space: 6 }) {
                Text(this.text('快速设置', 'Quick settings')).fontSize(14).fontColor($r('app.color.ui_text'))
                SymbolGlyph($r('sys.symbol.chevron_up')).fontSize('12vp').fontColor([$r('app.color.ui_text')])
              }
              .padding({ left: 16, right: 12, top: 9, bottom: 9 })
              .constraintSize({ minHeight: 44 })
              .borderRadius(USE_FLAT_PANELS ? 16 : { topLeft: 16, topRight: 16 })
              .backgroundColor($r('app.color.ui_container'))
              .id('hdy-quick')
              .enabled(this.storesReady)
              .onClick((): void => this.showPanel(HdyPanel.Quick))
            }
          }
          .width('100%')
        }
        .width('100%')
        .constraintSize({ maxWidth: 620, minHeight: '100%' })
        .justifyContent(FlexAlign.SpaceBetween)
        .padding({ left: 16, right: 16 })
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
    }
    .radialGradient({
      center: ['50%', '42.5%'], radius: '100%',
      colors: [[this.config.theme === 'black' ? '#00000000' : $r('app.color.ui_sky'), 0], ['#00FFFFFF', 1]]
    })
    .width('100%')
    .layoutWeight(1)
  }

  @Builder
  settings() {
    SettingsPage({
      config: this.config, profiles: this.profiles, flags: this.flags, quick: false,
      excluded: this.nodeView.excluded ?? [],
      connected: this.vpnStatus === VpnState.Connected,
      idle: this.vpnStatus === VpnState.Idle || this.vpnStatus === VpnState.Failed,
      section: $section, motion: this.motion, insetBottom: this.insetBottom,
      rootFooter: (): void => { this.tabBar(); }, editingCard: this.editingCard,
      showOldStores: this.oldStores && this.storesReady && !this.saving && this.vpnStatus === VpnState.Idle,
      onRemoveOldStores: (): void => this.confirmRemoveOldStores(),
      onLogs: (): void => this.showPanel(HdyPanel.Logs),
      onRulesUpdated: (): void => this.rulesUpdated(),
      onSave: (value: AppSettings, identity?: SubscriptionIdentity): Promise<boolean> => this.persistSettings(value, identity),
      onProfiles: (): void => this.showPanel(HdyPanel.Profiles),
      onNodes: (): void => this.showPanel(HdyPanel.Nodes)
    })
      .layoutWeight(1)
      .visibility(this.tab === 1 && !this.connections && !this.leakTest ? Visibility.Visible : Visibility.None)
  }

  @Builder
  tabBar() {
    Row() {
      this.tabItem(0, $r('sys.symbol.power'))
      this.tabItem(1, $r('sys.symbol.gearshape_fill'))
    }
    .width('100%')
    .padding({ bottom: this.insetBottom })
    .backgroundColor(this.config.theme === 'black' ? Color.Black : $r('app.color.ui_surface'))
  }

  private tabLabel(index: number): string {
    return index === 0 ? this.text('主页', 'Home') : this.text('设置', 'Settings');
  }

  @Builder
  tabItem(index: number, icon: Resource) {
    Column({ space: 4 }) {
      Stack() {
        Row()
          .width(64)
          .height(32)
          .borderRadius(16)
          .backgroundColor($r('app.color.ui_selected'))
          .scale({ x: this.tab === index ? 1 : 0.5, y: 1 })
          .opacity(this.tab === index ? 1 : 0)
          .animation({ duration: 235, curve: Curve.EaseOut })
        SymbolGlyph(icon)
          .fontSize('22vp')
          .fontColor([this.tab === index ? $r('app.color.ui_text') : $r('app.color.ui_secondary')])
      }
      Text(this.tabLabel(index))
        .fontSize(12)
        .fontWeight(this.tab === index ? FontWeight.Medium : FontWeight.Regular)
        .fontColor(this.tab === index ? $r('app.color.ui_text') : $r('app.color.ui_secondary'))
    }
    .layoutWeight(1)
    .padding({ top: 12, bottom: 14 })
    .accessibilityGroup(true)
    .id('hdy-tab-' + index)
    .enabled(index === 0 || this.storesReady)
    .accessibilityText((this.tab === index ? this.text('已选，', 'Selected, ') : '') + this.tabLabel(index))
    .onClick((): void => {
      this.tab = index;
    })
  }

  @Builder
  downloadBar() {
    Row({ space: 10 }) {
      LoadingProgress().width(20).height(20).color($r('app.color.ui_accent'))
      Text(this.requestStatus).layoutWeight(1).fontSize(14).fontColor($r('app.color.ui_text')).maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis }).id('hdy-download-status')
      Button(this.batchRunning ? this.text('停止更新', 'Stop updates') : '取消').id('hdy-download-stop').enabled(this.canCancel)
        .height(44).fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_surface'))
        .onClick((): void => { this.download?.cancel(); })
    }.width('100%').padding({ left: 12, right: 4, top: 4, bottom: 4 }).borderRadius(18)
    .backgroundColor($r('app.color.ui_container')).systemMaterial(this.nodeSurface)
    .transition(TransitionEffect.OPACITY)
  }

  @Builder
  batchBar() {
    Row({ space: 4 }) {
      Button({ type: ButtonType.Normal }) {
        Row({ space: 8 }) {
          if (this.batchRunning) {
            LoadingProgress().width(20).height(20).color($r('app.color.ui_accent'))
          }
          Text((this.batchStopped ? '已停止，' : '') + updateSummary(this.batchRows))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1).fontSize(14)
            .fontColor($r('app.color.ui_text'))
          SymbolGlyph($r('sys.symbol.chevron_down')).fontSize('14vp').fontColor([$r('app.color.ui_accent')])
        }.width('100%')
      }.backgroundColor(Color.Transparent).layoutWeight(1).height(44).padding({ left: 14, right: 10 })
      .id('hdy-batch-open').onClick((): void => { this.showPanel(HdyPanel.Updates); })
      if (!this.batchRunning) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize('15vp').fontColor([$r('app.color.ui_secondary')])
        }.height(44).width(44).accessibilityText('收起更新结果').backgroundColor(Color.Transparent)
        .onClick((): void => { this.showBatch = false; })
      }
    }.width('100%').height(48).backgroundColor($r('app.color.ui_container')).systemMaterial(this.nodeSurface)
    .transition(TransitionEffect.OPACITY)
  }

  @Builder
  appContent() {
    Column() {
      if (this.leakTest) {
        HdyLeakTest({
          online: this.vpnStatus === VpnState.Connected, foreground: this.visible, config: this.config,
          idle: this.vpnStatus === VpnState.Idle || this.vpnStatus === VpnState.Failed,
          changing: this.vpnDetail.length > 0, networkPage: this.networkPage,
          request: (raw: string): Promise<string> => this.controller.diagnostics(raw),
          onNetwork: (): void => { this.networkPage = true; },
          onServices: (): void => this.showInfo(this.member()),
          onError: (message: string): void => this.toast(message),
          onBack: (): void => this.closeTest()
        }).layoutWeight(1).padding({ bottom: this.insetBottom })
          .transition(TransitionEffect.move(TransitionEdge.END).combine(TransitionEffect.OPACITY))
      } else if (this.connections) {
        HdyConnections({
          appMode: this.config.appMode, apps: this.config.apps, self: this.inputContext().applicationInfo.name,
          connected: this.vpnStatus === VpnState.Connected, foreground: this.visible,
          names: this.profiles[0]?.nodes ?? [], chainNode: this.hopName(),
          request: (raw: string): Promise<string> => this.controller.diagnostics(raw),
          onBack: (): void => { this.connections = false; }
        })
          .layoutWeight(1)
          .padding({ bottom: this.insetBottom })
          .transition(TransitionEffect.move(TransitionEdge.END).combine(TransitionEffect.OPACITY))
      } else if (this.tab === 0) {
        this.hdyHeader()
        this.home()
      }
      // Keep the editor mounted while a shortcut displays the home page.
      // Returning to Settings restores the user's unsaved input.
      if (this.tab === 1 || this.section.length > 0) {
        this.settings()
      }
      if (!this.sheetVisible && this.saving && !this.batchRunning && this.requestStatus) {
        this.downloadBar()
      } else if (!this.sheetVisible && (this.showBatch || this.batchRunning) && this.batchRows.length) {
        this.batchBar()
      }
      if (!this.connections && !this.leakTest && this.tab === 0) {
        this.tabBar()
      }
    }
    .width('100%')
    .height('100%')
    .padding({ top: this.insetTop, left: this.insetLeft, right: this.insetRight })
    .backgroundColor(this.config.theme === 'black' ? Color.Black : $r('app.color.ui_background'))
    .bindSheet($$this.sheetVisible, this.editSheet, {
      height: this.panelHeight(),
      detents: [this.panelHeight(), SheetSize.LARGE],
      onWillDismiss: (action: DismissSheetAction): void => this.dismissPanel(action),
      keyboardAvoidMode: this.panel === HdyPanel.Add || this.panel === HdyPanel.Details ?
        SheetKeyboardAvoidMode.RESIZE_ONLY : SheetKeyboardAvoidMode.TRANSLATE_AND_SCROLL,
      preferType: this.fullPanel() ? SheetType.CONTENT_COVER : SheetType.BOTTOM,
      dragBar: !this.fullPanel(),
      showClose: false,
      maskColor: $r('app.color.ui_modal_mask'),
      backgroundColor: this.config.theme === 'black' ? Color.Black : $r('app.color.ui_background'),
      onDisappear: (): void => {
        this.routeLink = '';
        this.clearDraft();
        this.session?.display(this.visible, false);
        if (this.pendingLogin || this.loginAfterSheet) {
          this.loginAfterSheet = false;
          this.loginIfNeeded(false);
        }
        this.incoming();
      }
    })
  }

  build() {
    Stack() {
      if (this.welcoming) {
        HdyWelcome({ onStart: (region: string, language: string): Promise<boolean> => this.finishWelcome(region, language) })
          .padding({ top: this.insetTop, bottom: this.insetBottom + 16, left: this.insetLeft, right: this.insetRight })
          .backgroundColor($r('app.color.ui_background'))
      } else {
        this.appContent()
      }
      if (this.vpnPrompt) {
        Scroll() {
          HdyVpnLogin({
            name: this.vpnPrompt.name, protocol: this.vpnPrompt.protocol, fingerprint: this.vpnPrompt.fingerprint ?? '',
            changed: !!this.vpnPrompt.changed, busy: this.loginBusy,
            onCancel: (): void => this.cancelLogin(),
            onSubmit: (username: string, password: string): void => { this.submitLogin(username, password); }
          })
        }.scrollBar(BarState.Off).width('100%').height('100%').align(Alignment.Center)
        .padding({ top: this.insetTop + 18, bottom: Math.max(this.insetBottom, this.keyboard) + 18,
          left: this.insetLeft + 20, right: this.insetRight + 20 })
        .backgroundColor($r('app.color.ui_modal_mask'))
        .backdropBlur(USE_FLAT_PANELS ? 0 : 44)
        .id('hdy-vpn-scrim')
        .transition(TransitionEffect.OPACITY)
      }
    }.width('100%').height('100%')
  }
}
