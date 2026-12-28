import { HdyFilterNet } from '../components/HdyFilterNet';
import { AppSettings, autoModeLabel, RouteRule, QUICK_ITEMS, copySettings, resetNetworkSettings, newRule, validateSettings, entersVpn,
  defaultIdentity, SubscriptionIdentity, copyRule, showKillSwitchQuick, routingKeys, removeStaleChoices } from './SettingsStore';
import { editableRule, FILE_LABELS, routeItems, RouteItem, RULE_ACTIONS, RULE_ACTION_NAMES, setRouteEnabled, parseProxyExpression,
  routeFilters, resetRoutes } from './RouteModel';
import { isBuiltinName } from './RuleExchange';
import { HdyRuleGroup } from './RuleGroupsEditor';
import { githubMirror } from '../profiles/PublicGithub';
import { HdyRouteTransfer } from './RouteTransfer';
import { HdyKillSwitch, KILL_ROSE } from './KillSwitchEditor';
import { HdyRuleSetsEditor } from './RuleSetsEditor';
import { HdyRuleLibraryEditor } from './RuleLibraryEditor';
import { HdyDnsEditor } from './DnsEditor';
import { HdyConfigKey } from './HdyConfigKey';
import { routeFamily, ROUTE_FAMILIES, TRUST_LABELS, TRUST_STORES } from './SettingsStore';
import { APP_MODES, APP_NAMES, EGRESS, EGRESS_NAMES, HdyChoice, HdySetting, RESOLVERS, RESOLVER_NAMES } from './SettingsWidgets';
import { HdyRuleEditor } from './RuleEditor';
import { loadOwnerBindings, OwnerBinding, ownerBindingsExpiry, ownerBundle } from './OwnerBindings';
import { HdyTuning } from './SettingsEditors';
import { HdyAppsEditor } from './AppsEditor';
import { ChainSelection, HdyChainEditor, HdyChainPicker } from './ChainEditor';
import { syncSettingsPath } from './SettingsNavigation';
import { resetPreferences } from './UserPreferences';
import { HdyChainQuick } from './ChainQuick';
import { HdySettingsTransfer } from './SettingsTransfer';
import { HdyLanSharing, HdyServiceMode, HdyProxyEditor, HdyProxyDetails } from './ProxyEditor';
import { HdyAutoEditor, HdyTlsEditor } from './NetworkEditors';
import { AUTO_NODE, VpnProfile } from '../profiles/ProfileStore';
import { FlagInfo } from '../profiles/NodeDiagnostics';
import { regionSummary } from './AutoRegions';
import { BUILTIN_FILES, regionLabel, ROUTE_NAMES, ROUTE_REGIONS, setRegionalDns } from './SettingsStore';
import { uiMaterial } from '@kit.ArkUI';
import { nodeMaterial } from '../components/Material';
import { localizedMode, useEnglish } from './Experience';
import { HdyAbout } from './HdyAbout';
import { HdyFeedback } from './HdyFeedback';
import { HdyCardEditor } from '../switchform/HdyCardEditor';

const QUICK_NAMES: string[] = ['服务模式', '局域网共享', '落地代理', '前置代理',
  'IPv6 路由', '分应用路由', '绕过局域网', '默认出站', '远程 DNS', '路由规则'];
const THEME_MODES: string[] = ['system', 'light', 'dark', 'black'];
const THEME_NAMES: string[] = ['跟随系统', '浅色', '深色', '纯黑'];

@Component
export struct SettingsPage {
  @Prop cardView: string = '';
  @Prop editingCard: string = '';
  @StorageLink('hdyLanguage') private language: string = 'system';
  @Prop config: AppSettings;
  @Prop profiles: VpnProfile[] = [];
  @Prop flags: FlagInfo[] = [];
  @Prop excluded: number[] = [];
  @Prop quick: boolean = false;
  @Prop routeLink: string = '';
  @Prop connected: boolean = false;
  @Prop idle: boolean = false;
  @Prop showOldStores: boolean = false;
  onRemoveOldStores?: () => void;
  @Link @Watch('sectionChanged') section: string;
  @Prop insetBottom: number = 0;
  @Prop motion: boolean = true;
  @BuilderParam rootFooter?: () => void;
  private paths: NavPathStack = new NavPathStack();
  private navigationEpoch: number = 0;
  @State private chainSelection: ChainSelection = { profileId: '', endpoint: '', group: false };
  onSave: (data: AppSettings, identity?: SubscriptionIdentity) => Promise<boolean> =
    async (_data: AppSettings): Promise<boolean> => false;
  onProfiles?: () => void;
  onRulesUpdated?: () => void;
  onNodes?: () => void;
  onLogs?: () => void;
  onClose?: () => void;
  @State private editing: RouteRule = newRule();
  @State private enablingSource: boolean = false;
  @State private currentSources: string[] = [];
  @State private checkedSources: boolean = false;
  private sourceEpoch: number = 0;
  private sourceTimer: number = -1;
  @State private orderPreview: RouteItem[] = [];
  @State private groupFilter: string = '';
  private duplicateKey: string = '';
  private quickDirection: string = '';
  private quickMethod: string = '';
  @State private errorText: string = '';
  @State private pending: boolean = false;
  @StorageLink('hdyGithubMirror') private mirror: string = '';
  @State private mirrorDraft: string = '';
  @State private showMirror: boolean = false;
  private selfBundle: string = '';
  private readonly regionSurface: uiMaterial.Material | undefined = nodeMaterial();

  aboutToAppear(): void {
    this.selfBundle = this.getUIContext().getHostContext()?.applicationInfo.name ?? 'com.sitkinyip.hiddify';
    syncSettingsPath(this.paths, this.section, this.quick, false);
  }

  aboutToDisappear(): void {
    this.navigationEpoch++;
    this.stopSourceCheck();
  }

  private sectionChanged(): void {
    this.navigationEpoch++;
    syncSettingsPath(this.paths, this.section, this.quick, this.motion);
    this.showMirror = false;
    this.mirrorDraft = '';
    if (!this.section) {
      this.quickDirection = '';
      this.quickMethod = '';
    }
    this.errorText = '';
  }

  private navigate(next: string): void {
    this.routeLink = '';
    this.section = next;
  }

  // Ignore a late import result if the user already left this instance.
  private finishImport(page: string): () => void {
    const origin = this.navigationEpoch;
    return (): void => {
      if (this.navigationEpoch === origin) {
        this.back(page);
      }
    };
  }

  private back(page: string): void {
    if (page !== this.section) {
      return;
    }
    const pages = this.paths.getAllPathName();
    this.navigate(pages[pages.length - 2] ?? '');
  }

  private openQuickChain(direction: string, method: string = ''): void {
    this.quickDirection = direction;
    this.quickMethod = method;
    this.navigate('chain');
  }

  private publish(next: AppSettings, close: boolean = false, identity?: SubscriptionIdentity,
    onSaved?: () => void): void {
    if (this.pending) {
      return;
    }
    this.errorText = validateSettings(next, this.selfBundle);
    if (this.errorText) {
      return;
    }
    this.persist(next, close, identity, onSaved);
  }

  private async persist(next: AppSettings, close: boolean, identity?: SubscriptionIdentity,
    onSaved?: () => void): Promise<void> {
    const origin = this.navigationEpoch;
    this.pending = true;
    try {
      if (!await this.onSave(next, identity)) {
        return;
      }
      onSaved?.();
      if (close && this.navigationEpoch === origin) {
        this.back(this.section);
      }
    } catch {
      if (this.navigationEpoch === origin) {
        this.errorText = '设置未保存，请重试';
      }
    } finally {
      if (this.orderPreview.length > 0) {
        this.orderPreview = [];
      }
      this.pending = false;
    }
  }

  private choose(key: string, entry: string): void {
    const next = copySettings(this.config);
    if (key === 'theme') {
      next.theme = entry;
    } else if (key === 'trust') {
      next.certificateStore = entry;
    } else if (key === 'dns') {
      next.dns = entry;
    } else {
      next.final = entry;
    }
    this.publish(next);
  }

  private changeSwitch(key: string, enabled: boolean): void {
    const next = copySettings(this.config);
    if (key === 'lan') {
      next.bypassLan = enabled;
    } else if (key === 'china') {
      next.cnDirect = enabled;
      if (enabled) {
        next.splitDns = true;
      }
    } else if (key === 'ads') {
      next.blockAds = enabled;
    } else if (key === 'quic') {
      next.blockQuic = enabled;
    } else if (key === 'notify') {
      next.notify = enabled;
    } else if (key === 'noticeSpeed') {
      next.noticeSpeed = enabled;
    } else if (key === 'noticeNames') {
      next.noticeNames = enabled;
    } else if (key === 'memory') {
      next.memoryLimit = enabled;
    } else if (key === 'haptics') {
      next.haptics = enabled;
    } else if (key === 'resolve') {
      next.resolveDestination = enabled;
    }
    this.publish(next);
  }

  private customize(key: string, enabled: boolean): void {
    const next = copySettings(this.config);
    if (key === 'kill') {
      next.killSwitchInQuickSettings = enabled;
    } else {
      next.quickItems = QUICK_ITEMS.filter((item: string): boolean =>
        item === key ? enabled : this.config.quickItems.includes(item));
    }
    this.publish(next);
  }

  private reset(): void {
    this.getUIContext().showAlertDialog({
      title: '恢复默认设置？',
      message: '将重置网络、界面、测速和更新偏好，清除自定义规则、分应用名单和订阅设备标识。保留配置文件和断网保护设置。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: {
        value: '恢复默认', fontColor: $r('app.color.ui_error'),
        action: (): void => this.publish(resetNetworkSettings(this.config), this.section === 'advanced',
          defaultIdentity(), resetPreferences)
      }
    });
  }

  private edit(rule: RouteRule, duplicate: string = ''): void {
    this.enablingSource = false;
    this.editing = copyRule(rule);
    this.duplicateKey = duplicate;
    if (duplicate) {
      this.editing.id = newRule().id;
      this.editing.enabled = false;
      this.editing.name = this.editing.name.slice(0, 75) + ' 副本';
    }
    this.navigate('rule');
  }

  private commitRule(rule: RouteRule): void {
    if (isBuiltinName(rule.name)) {
      this.errorText = '此名称已由内置规则使用，请换一个名称';
      return;
    }
    const next = copySettings(this.config);
    const index = next.rules.findIndex((item: RouteRule): boolean => item.id === rule.id);
    if (index === -1) {
      next.ruleOrder = routingKeys(next);
      next.ruleOrder.splice(next.ruleOrder.indexOf(this.duplicateKey) + 1, 0, 'rule:' + rule.id);
      next.rules.push(rule);
    } else {
      next.rules[index] = rule;
    }
    removeStaleChoices(next);
    this.publish(next, true);
  }

  private move(from: number, to: number): void {
    const order = routingKeys(this.config);
    if (this.pending || from === to || from < 0 || to < 0 ||
      from >= order.length || to >= order.length) {
      return;
    }
    const next = copySettings(this.config);
    order.splice(to, 0, order.splice(from, 1)[0]);
    next.ruleOrder = order;
    // ArkUI requires the drag target order synchronously inside onMove.
    // Until the write completes, keep the old persisted order for rollback.
    this.orderPreview = routeItems(next);
    this.persist(next, false);
  }

  private ruleIndex(id: string): number {
    return routingKeys(this.config).indexOf(id);
  }

  private shift(id: string, delta: number): void {
    const index = this.ruleIndex(id);
    this.move(index, index + delta);
  }

  private remove(id: string): void {
    this.getUIContext().showAlertDialog({
      title: '删除规则？',
      message: '此操作无法撤销。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: {
        value: '删除', fontColor: $r('app.color.ui_error'),
        action: (): void => {
          const next = copySettings(this.config);
          next.rules = next.rules.filter((rule: RouteRule): boolean => rule.id !== id);
          next.ruleOrder = routingKeys(next);
          removeStaleChoices(next);
          this.publish(next);
        }
      }
    });
  }

  private text(zh: string, en: string): string {
    return useEnglish(this.language) ? en : zh;
  }

  private titleText(page: string): string {
    switch (page) {
      case 'general': return this.text('通用', 'General');
      case 'feedback': return this.text('反馈问题', 'Report a problem');
      case 'cards': return this.text('桌面卡片', 'Home screen cards');
      case 'importSettings': return this.text('导入设置', 'Import settings');
      case 'exportSettings': return this.text('导出设置', 'Export settings');
      case 'subscription': return this.text('订阅', 'Subscriptions');
      case 'chain': return this.text('链式代理', 'Proxy chain');
      case 'kill': return this.text('断网保护', 'Kill switch');
      case 'chainProfile': return this.text('选择配置文件', 'Choose profile');
      case 'chainNode': return this.text('选择节点', 'Choose proxy');
      case 'tls': return this.text('TLS 技巧', 'TLS tricks');
      case 'advanced': return this.text('高级', 'Advanced');
      case 'auto': return this.text('自动选择', 'Auto selection');
      case 'filterNet': return 'FilterNet';
      case 'test': return this.text('连接测试', 'Connection test');
      case 'routing': return this.text('路由', 'Routing');
      case 'group': return this.text('规则节点组', 'Rule groups');
      case 'exchange': return this.text('导入与导出', 'Import and export');
      case 'apps': return this.text('分应用路由', 'Per-app routing');
      case 'rule': return this.config.rules.some((rule: RouteRule): boolean =>
        rule.id === this.editing.id) ? '编辑规则' : '添加规则';
      case 'dns': return 'DNS';
      case 'sets': return this.text('自定义规则集', 'Custom rule sets');
      case 'library': return this.text('内置规则库', 'Built-in rules');
      case 'inbound': return this.text('入站', 'Inbound');
      case 'proxyLocal':
      case 'proxyLan': return this.text('代理连接信息', 'Proxy details');
      case 'customize': return this.text('自定义', 'Customize');
      case 'about': return this.text('关于', 'About');
      default: return this.text('设置', 'Settings');
    }
  }

  @Builder
  headerBar(page: string) {
    Row({ space: 8 }) {
      if (page.length > 0) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.arrow_left'))
            .fontSize('21vp').fontColor([$r('app.color.ui_text')])
        }
        .width(44)
        .height(44)
        .backgroundColor(Color.Transparent)
        .accessibilityText(this.text('返回', 'Back'))
        .id('hdy-setting-back')
        .onClick((): void => this.back(page))
      }
      Text(this.quick && page === '' ? this.text('快速设置', 'Quick settings') : this.titleText(page))
        .maxLines(1)
        .minFontSize(16).maxFontSize(this.quick && page.length === 0 ? 25 : 22)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.ui_text'))
        .layoutWeight(1)
      if (page === 'routing') {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.plus')).fontSize('23vp').fontColor([$r('app.color.ui_accent')])
        }
        .height(44)
        .width(44)
        .backgroundColor(Color.Transparent)
        .accessibilityText('添加规则')
        .id('hdy-rule-plus')
        .onClick((): void => this.edit(newRule()))
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.more')).fontSize('21vp').fontColor([$r('app.color.ui_text')])
        }
        .width(44).height(44).backgroundColor(Color.Transparent)
        .accessibilityText('路由操作').id('hdy-route-more')
        .bindMenu([
          { value: '导入与导出', action: (): void => this.navigate('exchange') },
          { value: '恢复默认规则', action: (): void => this.resetRules() }
        ])
      } else if (page === '' && this.quick && !this.cardView) {
        Button(this.text('自定义', 'Customize'))
          .fontSize(14)
          .height(44).padding({ left: 12, right: 12 })
          .fontColor($r('app.color.ui_accent'))
          .backgroundColor(Color.Transparent)
          .onClick((): void => this.navigate('customize'))
      } else if (page === '' && !this.quick) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.more')).fontSize('24vp').fontColor([$r('app.color.ui_text')])
        }
        .height(44)
        .width(44)
        .backgroundColor(Color.Transparent)
        .accessibilityText('更多操作')
        .id('hdy-settings-more')
        .bindMenu([
          { value: this.text('导入设置', 'Import settings'), action: (): void => this.navigate('importSettings') },
          { value: this.text('导出设置', 'Export settings'), action: (): void => this.navigate('exportSettings') },
          { value: '恢复默认设置', action: (): void => this.reset() }
        ])
      }
      if (this.quick) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize('19vp').fontColor([$r('app.color.ui_secondary')])
        }
        .height(44)
        .width(44)
        .id('hdy-quick-close')
        .accessibilityText('关闭')
        .backgroundColor(Color.Transparent)
        .onClick((): void => { this.onClose?.(); })
      }
    }
    .width('100%')
    .constraintSize({ minHeight: this.quick ? 44 : 64 })
    .padding({ left: page.length === 0 ? 0 : 2 })
  }

  @Builder
  caption(zh: string, en: string) {
    Text(this.text(zh, en))
      .fontColor($r('app.color.ui_accent'))
      .fontSize(14)
      .fontWeight(FontWeight.Medium)
      .width('100%')
      .padding({ top: 14, bottom: 8, left: 4 })
  }

  @Builder
  rootRows() {
    HdySetting({ label: this.text('通用', 'General'), icon: $r('sys.symbol.rectangle_on_rectangle'),
      onOpen: (): void => this.navigate('general') })
      .id('hdy-setting-general')
    HdySetting({ label: this.text('订阅', 'Subscriptions'), icon: $r('sys.symbol.doc_text'),
      onOpen: (): void => this.navigate('subscription') })
      .id('hdy-setting-subscription')
    HdySetting({ label: this.text('链式代理', 'Proxy chain'), icon: $r('sys.symbol.link'),
      summary: this.config.chainStatus === 'unblocker' ? this.text('前置代理', 'Entry proxy') :
        (this.config.chainStatus === 'extra_security' ? this.text('落地代理', 'Exit proxy') : ''),
      onOpen: (): void => this.navigate('chain') })
      .id('hdy-setting-chain')
    HdySetting({ label: this.text('断网保护', 'Kill switch'), icon: $r('sys.symbol.lock_shield'),
      iconTint: this.config.killSwitch ? KILL_ROSE : '',
      summary: this.config.killSwitch ? this.text('已开启 · 代理中断时暂停联网', 'On · Block traffic on disconnect') : this.text('已关闭', 'Off'),
      onOpen: (): void => this.navigate('kill') })
      .id('hdy-setting-kill')
    HdySetting({ label: this.text('自动选择', 'Auto selection'), icon: $r('sys.symbol.wand_and_stars'),
      summary: localizedMode(autoModeLabel(this.config), this.language) + (this.config.autoRegions?.length ?
        ' · ' + regionSummary(this.config.autoRegions, useEnglish(this.language)) : ''),
      onOpen: (): void => this.navigate('auto') })
      .id('hdy-setting-auto')
    HdySetting({ label: this.text('路由', 'Routing'), icon: $r('sys.symbol.network_acceleration'),
      onOpen: (): void => this.navigate('routing') })
      .id('hdy-setting-routing')
    HdySetting({ label: 'DNS', icon: $r('sys.symbol.externaldrive'),
      onOpen: (): void => this.navigate('dns') })
      .id('hdy-setting-dns')
    HdySetting({ label: this.text('入站', 'Inbound'), icon: $r('sys.symbol.arrow_left_arrow_right'),
      onOpen: (): void => this.navigate('inbound') })
      .id('hdy-setting-inbound')
    HdySetting({ label: this.text('TLS 技巧', 'TLS tricks'), icon: $r('sys.symbol.lock'),
      onOpen: (): void => this.navigate('tls') })
      .id('hdy-setting-tls')
    HdySetting({ label: this.text('高级', 'Advanced'), icon: $r('sys.symbol.slider_horizontal_2'),
      onOpen: (): void => this.navigate('advanced') })
      .id('hdy-setting-advanced')
    Divider().color($r('app.color.ui_divider')).margin({ top: 8, bottom: 8 })
    if (this.onLogs) {
      HdySetting({ label: this.text('日志', 'Logs'), icon: $r('sys.symbol.doc_text_badge_clock'),
        onOpen: (): void => { this.onLogs?.(); } })
        .id('hdy-setting-logs')
    }
    HdySetting({ label: this.text('关于', 'About'), icon: $r('sys.symbol.info_circle'),
      onOpen: (): void => this.navigate('about') })
      .id('hdy-setting-about')
  }

  @Builder
  appRoute() {
    HdySetting({ label: this.text('分应用路由', 'Per-app routing'), icon: $r('sys.symbol.square_grid_2x2'),
      summary: this.config.appMode === 'all' ? '全部应用' :
        APP_NAMES[APP_MODES.indexOf(this.config.appMode)] + ' · ' + this.config.apps.length + ' 个应用',
      onOpen: (): void => this.navigate('apps') })
      .id('hdy-setting-apps')
  }

  @Builder
  lanRoute() {
    HdySetting({ label: this.text('绕过局域网', 'Bypass LAN'), icon: $r('sys.symbol.wifi'),
      switchRow: true, checked: this.config.bypassLan,
      onSwitch: (next: boolean): void => this.changeSwitch('lan', next) })
      .id('hdy-setting-lan')
  }

  private changeFamily(mode: string): void {
    if (mode === routeFamily(this.config) || !ROUTE_FAMILIES.includes(mode)) {
      return;
    }
    const apply = (): void => {
      const next = copySettings(this.config);
      next.ipv6Mode = mode;
      next.ipv6 = mode !== 'ipv4_only';
      this.publish(next);
    };
    if (!this.config.ipv6 && mode !== 'ipv4_only') {
      this.getUIContext().showAlertDialog({
        title: '启用 IPv6 路由？',
        message: '部分节点没有 IPv6 出口，可能导致网站打不开。遇到问题时可切回「仅 IPv4」。',
        primaryButton: { value: '取消', action: (): void => {} },
        secondaryButton: { value: '启用', action: apply }
      });
    } else {
      apply();
    }
  }

  @Builder
  v6() {
    this.caption('IPv6 路由', 'IPv6 routing')
    HdyChoice({ options: ROUTE_FAMILIES, labels: ['仅 IPv4', '优先 IPv4', '优先 IPv6'],
      choice: routeFamily(this.config), onPick: (mode: string): void => this.changeFamily(mode) })
      .id('hdy-setting-ipv6')
  }

  @Builder
  dnsChoice() {
    this.caption('远程 DNS', 'Remote DNS')
    HdyChoice({ options: RESOLVERS, labels: RESOLVER_NAMES, choice: this.config.dns,
      onPick: (key: string): void => this.choose('dns', key) })
  }

  @Builder
  outboundChoice() {
    this.caption('默认出站', 'Default outbound')
    HdyChoice({ options: EGRESS, labels: EGRESS_NAMES, choice: this.config.final,
      onPick: (key: string): void => this.choose('final', key) })
    Text(this.config.final === 'proxy' ? '不匹配任何规则的流量经过代理' :
      (this.config.final === 'direct' ? '只有规则发往代理的流量才使用代理' : '不匹配任何规则的流量会被拦截'))
      .fontSize(13)
      .fontColor($r('app.color.ui_secondary'))
      .margin({ left: 4, top: 8, bottom: 12 })
  }

  private resetRules(): void {
    this.getUIContext().showAlertDialog({
      title: '恢复默认规则？',
      message: '将删除自定义路由和节点组，保留已下载的规则集并停用。局域网和国内流量将直连。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '恢复', fontColor: $r('app.color.ui_error'),
        action: (): void => this.publish(resetRoutes(this.config)) }
    });
  }

  private toggleId(key: string): string {
    switch (key) {
      case 'builtin:blockAds': return 'hdy-setting-ads';
      case 'builtin:bypassRegion': return 'hdy-setting-cn';
      case 'builtin:bypassLan': return 'hdy-setting-lan';
      case 'builtin:systemDirect': return 'hdy-setting-system';
      default: return 'hdy-route-switch-' + this.ruleIndex(key);
    }
  }

  private toggleRule(key: string, enabled: boolean): void {
    const rule = this.config.rules.find((item: RouteRule): boolean => 'rule:' + item.id === key);
    if (enabled && rule?.packageNames?.length) {
      // Re-enable through the editor so imports and duplicates always receive
      // a fresh local review before starting to use the snapshot.
      this.edit(rule);
      this.enablingSource = true;
      return;
    }
    const next = copySettings(this.config);
    setRouteEnabled(next, key, enabled);
    this.publish(next);
  }

  // A ForEach row can survive edits to conditions hidden by its summary.
  // Re-read by stable key so opening or copying it never restores old data.
  private openItem(key: string, duplicate: boolean = false): void {
    const item = routeItems(this.config).find(row => row.key === key);
    if (!item) {
      return;
    }
    if (duplicate) {
      this.edit(editableRule(item), item.key);
      return;
    }
    if (item.rule) {
      this.edit(item.rule);
    } else if (item.set) {
      this.navigate('sets');
    } else {
      const source = editableRule(item);
      const matches = source.ipCidrs.concat(source.domainSuffixes);
      source.ruleSets?.forEach((file: string): void => {
        matches.push(FILE_LABELS[BUILTIN_FILES.indexOf(file)] ?? file);
      });
      this.getUIContext().showAlertDialog({
        title: item.name,
        message: RULE_ACTION_NAMES[RULE_ACTIONS.indexOf(source.outbound)] + ' · 内置规则\n' + matches.join('\n'),
        primaryButton: { value: '关闭', action: (): void => {} },
        secondaryButton: { value: '复制为自定义规则', action: (): void => this.openItem(key, true) }
      });
    }
  }

  private groupSummary(filter: string): string {
    if (this.config.chainStatus === 'extra_security') {
      return '落地代理已启用，使用主代理';
    }
    const choice = this.config.ruleChoices?.find(c => c.profile === this.profiles[0]?.id && c.filter === filter);
    switch (choice?.mode) {
      case 'node': return this.profiles[0]?.nodes.includes(choice.node) ? choice.node : '原节点已移除，使用默认策略';
      case 'balance': return '负载均衡';
      case 'auto': return '自动选择';
      default: return '默认策略';
    }
  }

  private stopSourceCheck(): void {
    this.sourceEpoch++;
    clearTimeout(this.sourceTimer);
  }

  private async checkSources(): Promise<void> {
    this.stopSourceCheck();
    this.checkedSources = false;
    this.currentSources = [];
    const needed = new Set<string>();
    for (const rule of this.config.rules) {
      if (rule.enabled && rule.packageNames) {
        rule.packageNames.forEach((name: string): void => { needed.add(name); });
      }
    }
    if (!needed.size) {
      return;
    }
    const epoch = this.sourceEpoch;
    const filesDir = this.getUIContext().getHostContext()?.filesDir ?? '';
    const bindings = await loadOwnerBindings(filesDir);
    if (this.sourceEpoch !== epoch) {
      return;
    }
    const remaining = ownerBindingsExpiry(bindings) - Date.now();
    if (remaining > 0) {
      this.currentSources = bindings.filter((item: OwnerBinding): boolean =>
        needed.has(item.bundleName) && ownerBundle(bindings, item.uid) === item.bundleName)
        .map((item: OwnerBinding): string => item.bundleName);
      this.sourceTimer = setTimeout((): void => {
        if (this.sourceEpoch === epoch) {
          this.currentSources = [];
        }
      }, remaining);
    }
    this.checkedSources = true;
  }

  private sourceWarning(item: RouteItem): string {
    const names = item.rule?.packageNames;
    if (!item.enabled || !names?.length) {
      return '';
    }
    if (names.some((name: string): boolean => !entersVpn(this.config.appMode, this.config.apps, name))) {
      return '部分来源应用未纳入 VPN，请调整分应用路由或停用此规则';
    }
    if (this.checkedSources && names.some((name: string): boolean => !this.currentSources.includes(name))) {
      return '来源应用失效或清单超过 24 小时，请在电脑上同步来源应用';
    }
    return '';
  }

  private summaryText(item: RouteItem): string {
    if (item.set) {
      return '规则集 · ' + RULE_ACTION_NAMES[RULE_ACTIONS.indexOf(item.set.outbound)];
    }
    if (!item.rule) {
      switch (item.key) {
        case 'builtin:bypassLan': return '本地网络直连';
        case 'builtin:systemDirect': return '华为账号、推送和系统更新';
        case 'builtin:bypassRegion': return this.config.killSwitch && !this.config.killSwitchCustomRouting ?
          '断网保护已暂停地区直连' : '域名和 IP · 开启时启用 DNS 分流';
        default: return '含恶意软件、钓鱼和挖矿规则';
      }
    }
    const rule = item.rule;
    const parts = [RULE_ACTION_NAMES[RULE_ACTIONS.indexOf(rule.outbound)]];
    if (rule.packageNames?.length) {
      parts.push('来源应用 ' + rule.packageNames.length + ' 个');
    }
    if (rule.proxyFilter) {
      parts.push(parseProxyExpression(rule.proxyFilter).text);
    }
    if (rule.network !== 'all') {
      parts.push(rule.network.toUpperCase());
    }
    if (rule.ruleSets?.length) {
      parts.push(rule.ruleSets.length + ' 个规则集');
    }
    const matches = rule.domains.concat(rule.domainSuffixes, rule.domainKeywords, rule.ipCidrs, rule.ports,
      rule.domainRegexes ?? [], rule.sourceIPCidrs ?? [], rule.sourcePorts ?? [], rule.protocols ?? []);
    if (matches.length > 0) {
      parts.push(matches[0] + (matches.length > 1 ? ' 等 ' + matches.length + ' 项' : ''));
    }
    return parts.join(' · ');
  }

  @Builder
  ruleRow(rule: RouteItem) {
    Row({ space: 8 }) {
      SymbolGlyph($r('sys.symbol.line_3_horizontal'))
        .fontSize('18vp')
        .fontColor([$r('app.color.ui_secondary')])
        .accessibilityText('长按拖动排序')
      Column({ space: 4 }) {
        Text(rule.name)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontSize(16)
          .fontColor(rule.enabled ? $r('app.color.ui_text') : $r('app.color.ui_secondary'))
        Text(this.summaryText(rule))
          .fontSize(13)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor($r('app.color.ui_secondary'))
        if (this.sourceWarning(rule)) {
          Text(this.sourceWarning(rule)).fontSize(13).lineHeight(18).fontColor($r('app.color.ui_error'))
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .constraintSize({ minHeight: 44 })
      .justifyContent(FlexAlign.Center)
      .onClick((): void => this.openItem(rule.key))
      Row() {
        Toggle({ type: ToggleType.Switch, isOn: rule.enabled })
          .selectedColor($r('app.color.ui_accent'))
          .accessibilityLevel('no')
          .focusable(false)
          .hitTestBehavior(HitTestMode.None)
      }
      .height(46).id(this.toggleId(rule.key))
      .accessibilityText(rule.enabled ? '停用规则' : '启用规则')
      .onClick((): void => this.toggleRule(rule.key, !rule.enabled))
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.more')).fontSize('21vp').fontColor([$r('app.color.ui_text')])
      }
      .accessibilityText('规则操作')
      .backgroundColor(Color.Transparent)
      .width(44)
      .height(44)
      .id('hdy-rule-more-' + this.ruleIndex(rule.key))
      .bindMenu([
        { value: rule.rule || rule.set ? '编辑' : '查看', action: (): void => this.openItem(rule.key) },
        { value: '上移', enabled: this.ruleIndex(rule.key) > 0, action: (): void => this.shift(rule.key, -1) },
        { value: '下移', enabled: this.ruleIndex(rule.key) + 1 < routingKeys(this.config).length,
          action: (): void => this.shift(rule.key, 1) },
        { value: '复制', action: (): void => this.openItem(rule.key, true) },
        { value: '删除', enabled: !!rule.rule, action: (): void => this.remove(rule.key.slice(5)) }
      ])
    }
    .width('100%')
    .constraintSize({ minHeight: 66 })
    .padding({ top: 8, bottom: 8, left: 4 })
  }

  private changeRegion(region: string): void {
    if (this.pending || region === (this.config.routeRegion ?? 'cn') || !ROUTE_REGIONS.includes(region)) {
      return;
    }
    const next = copySettings(this.config);
    next.routeRegion = region;
    setRegionalDns(next, region);
    this.publish(next);
  }

  @Builder
  regionMenu() {
    Menu() {
      ForEach(ROUTE_REGIONS, (key: string, index: number) => {
        MenuItem({ content: ROUTE_NAMES[index] + (key === 'other' ? '' : ' (' + key + ')') })
          .selected((this.config.routeRegion ?? 'cn') === key)
          .selectIcon(true)
          .id('hdy-route-region-' + key)
          .onClick((): void => this.changeRegion(key))
      }, (key: string): string => key)
    }
  }

  @Builder
  regionPicker() {
    Row({ space: 12 }) {
      Text('直连地区').fontSize(17).fontColor($r('app.color.ui_text')).layoutWeight(1)
      Button({ type: ButtonType.Capsule }) {
        Row({ space: 8 }) {
          Text(regionLabel(this.config.routeRegion ?? 'cn')).maxLines(1).fontSize(15)
            .fontColor($r('app.color.ui_accent')).textOverflow({ overflow: TextOverflow.Ellipsis })
          SymbolGlyph($r('sys.symbol.chevron_down')).fontSize('13vp').fontColor([$r('app.color.ui_accent')])
        }
      }
      .constraintSize({ minHeight: 44, maxWidth: '65%' })
      .padding({ left: 16, right: 16 })
      .backgroundColor($r('app.color.ui_container')).systemMaterial(this.regionSurface)
      .animation({ duration: 180, curve: Curve.EaseOut })
      .id('hdy-route-region').bindMenu(this.regionMenu)
    }.width('100%').padding({ left: 4, right: 4 }).constraintSize({ minHeight: 60 })
  }

  @Builder
  githubSource() {
    HdySetting({ label: this.text('GitHub 备用源', 'GitHub mirror'), icon: $r('sys.symbol.externaldrive'),
      summary: this.mirror ? this.mirror.slice(8).split('/')[0] : '未设置',
      onOpen: (): void => {
        this.mirrorDraft = this.mirror;
        this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut }, (): void => {
          this.showMirror = !this.showMirror;
        });
      } }).id('hdy-github-source')
    if (this.showMirror) {
      Column({ space: 8 }) {
        Text('仅在公开目录、推荐名单或版本检查失败时使用。请选择可信的服务，留空可清除。')
          .fontSize(14).fontColor($r('app.color.ui_secondary')).width('100%')
        TextInput({ text: this.mirrorDraft, placeholder: 'https://…' })
          .id('hdy-github-url').maxLength(512).height(46).type(InputType.URL)
          .onChange((value: string): void => { this.mirrorDraft = value; })
        if (this.mirrorDraft.trim() && !githubMirror(this.mirrorDraft)) {
          Text('请输入不带账号和参数的 HTTPS 公网域名或路径')
            .fontSize(14).fontColor($r('app.color.ui_secondary')).width('100%')
        }
        Row({ space: 12 }) {
          Blank()
          Button('取消').fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_container'))
            .height(44).onClick((): void => { this.showMirror = false; this.mirrorDraft = ''; })
          Button('保存').height(44).backgroundColor($r('app.color.ui_accent')).id('hdy-github-save')
            .enabled(!this.mirrorDraft.trim() || !!githubMirror(this.mirrorDraft))
            .onClick((): void => {
              this.mirror = githubMirror(this.mirrorDraft);
              this.mirrorDraft = '';
              this.showMirror = false;
            })
        }.width('100%')
      }.width('100%').padding(8)
    }
  }

  @Builder
  routingRows() {
    List() {
      ListItem() {
        Column() {
          this.appRoute()
          HdySetting({ label: '路由前解析目标', icon: $r('sys.symbol.externaldrive'),
            summary: this.config.fakeDns && this.config.final === 'proxy' ?
              '使用 Fake DNS 时暂停解析' : '在匹配首条目标 IP 规则前解析域名',
            switchRow: true, checked: this.config.resolveDestination ?? false,
            onSwitch: (active: boolean): void => this.changeSwitch('resolve', active) }).id('hdy-setting-resolve')
          this.v6()
          HdySetting({ label: '阻止代理流量使用 QUIC', icon: $r('sys.symbol.network_acceleration'),
            switchRow: true, checked: this.config.blockQuic ?? false,
            onSwitch: (active: boolean): void => this.changeSwitch('quic', active) }).id('hdy-setting-quic')
          this.regionPicker()
          this.githubSource()
          HdySetting({ label: this.text('内置规则库', 'Built-in rules'), icon: $r('sys.symbol.arrow_clockwise'),
            summary: !this.config.ruleUpdateHours ? '手动更新' :
              (this.config.ruleUpdateHours === 24 ? '每天更新' : '每 ' + this.config.ruleUpdateHours / 24 + ' 天更新'),
            onOpen: (): void => this.navigate('library') }).id('hdy-setting-library')
          HdySetting({ label: this.text('自定义规则集', 'Custom rule sets'), icon: $r('sys.symbol.doc_text'),
            summary: this.config.ruleSets?.length ? this.config.ruleSets.length + ' 个自定义规则集' : '导入 JSON 或 SRS',
            onOpen: (): void => this.navigate('sets') }).id('hdy-setting-sets')
          Divider().color($r('app.color.ui_divider')).margin({ top: 10 })
          this.caption('路由规则', 'Routing rules')
          if (this.config.rules.length === 0) {
            Button('添加规则')
              .fontColor($r('app.color.ui_accent'))
              .backgroundColor($r('app.color.ui_container'))
              .height(46)
              .width('100%')
              .id('hdy-rule-add')
              .margin({ top: 8, bottom: 8 })
              .onClick((): void => this.edit(newRule()))
          } else {
            Text('按顺序匹配，首条命中的规则生效。')
              .fontSize(13)
              .fontColor($r('app.color.ui_secondary'))
              .width('100%')
              .padding({ left: 4, bottom: 8 })
          }
        }
        .width('100%')
      }
      ForEach(this.orderPreview.length > 0 ? this.orderPreview : routeItems(this.config), (rule: RouteItem) => {
        ListItem() {
          this.ruleRow(rule)
        }
      }, (rule: RouteItem): string => rule.key + (rule.enabled ? '1' : '0') + rule.name +
        this.summaryText(rule) + this.sourceWarning(rule))
      .onMove((from: number, to: number): void => this.move(from, to))
      ListItem() {
        Column() {
          Divider().color($r('app.color.ui_divider')).margin({ top: 10 })
          if (this.profiles.length > 0 && routeFilters(this.config).length) {
            this.caption('规则节点组', 'Rule groups')
            ForEach(routeFilters(this.config), (filter: string, index: number) => {
              HdySetting({ label: parseProxyExpression(filter).text, icon: $r('sys.symbol.network_acceleration'),
                summary: this.groupSummary(filter),
                onOpen: (): void => {
                  this.groupFilter = filter;
                  this.navigate('group');
                } }).id('hdy-rule-group-' + index)
            }, (filter: string): string => filter + ':' + this.groupSummary(filter))
            Divider().color($r('app.color.ui_divider')).margin({ top: 10 })
          }
          this.outboundChoice()
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
    }
    .layoutWeight(1)
    .width('100%')
    .scrollBar(BarState.Off)
  }

  private showQuick(key: string): boolean {
    return this.cardView ? this.cardView === key : this.config.quickItems.includes(key);
  }

  @Builder
  quickRows() {
    if (this.showQuick('mode')) {
      HdyServiceMode({ config: this.config, connected: this.connected, onCommit: (next: AppSettings): void => this.publish(next),
        onOpen: (): void => this.navigate('proxyLocal') })
    }
    if (this.showQuick('share')) {
      HdyLanSharing({ config: this.config, onCommit: (next: AppSettings): void => this.publish(next),
        onOpen: (): void => this.navigate('proxyLan') })
    }
    if (this.showQuick('extra')) {
      HdyChainQuick({ config: this.config, profiles: this.profiles, chainSide: 'extra_security',
        onOpen: (): void => this.openQuickChain('extra_security'),
        onMethod: (method: string): void => this.openQuickChain('extra_security', method),
        onCommit: (next: AppSettings): void => this.publish(next) })
    }
    if (this.showQuick('unblocker')) {
      HdyChainQuick({ config: this.config, profiles: this.profiles, chainSide: 'unblocker',
        onOpen: (): void => this.openQuickChain('unblocker'),
        onMethod: (method: string): void => this.openQuickChain('unblocker', method),
        onCommit: (next: AppSettings): void => this.publish(next) })
    }
    if (this.showQuick('ipv6')) {
      this.v6()
    }
    if (this.showQuick('apps')) {
      this.appRoute()
    }
    if (this.showQuick('lan')) {
      this.lanRoute()
    }
    if (this.showQuick('final')) {
      this.outboundChoice()
    }
    if (this.showQuick('dns')) {
      this.dnsChoice()
    }
    if (this.showQuick('rules')) {
      HdySetting({ label: this.text('路由规则', 'Routing rules'), icon: $r('sys.symbol.list_bullet'),
        summary: this.config.rules.length ? this.config.rules.length + ' 条' : '',
        onOpen: (): void => this.navigate('routing') })
        .id('hdy-quick-routing')
    }
    if (this.cardView === 'kill' || (!this.cardView && showKillSwitchQuick(this.config))) {
      if (!this.cardView && this.config.quickItems.length > 0) {
        Divider().color($r('app.color.ui_divider')).margin({ top: 8, bottom: 8 })
      }
      HdyKillSwitch({ config: this.config, quick: true, onCommit: (next: AppSettings): void => this.publish(next) })
    }
  }

  @Builder
  generalRows() {
    this.caption('语言', 'Language')
    HdyChoice({ options: ['system', 'zh', 'en'], labels: [this.text('跟随系统', 'System'), '简体中文', 'English'],
      choice: this.language, onPick: (key: string): void => { this.language = key; } })
    this.caption('主题模式', 'Appearance')
    HdyChoice({ options: THEME_MODES, labels: useEnglish(this.language) ? ['System', 'Light', 'Dark', 'Black'] : THEME_NAMES,
      choice: this.config.theme,
      onPick: (key: string): void => this.choose('theme', key) })
    HdySetting({ label: this.text('桌面卡片', 'Home screen cards'), icon: $r('sys.symbol.square_grid_2x2'),
      onOpen: (): void => this.navigate('cards') }).id('hdy-setting-cards')
    HdySetting({ label: this.text('VPN 状态通知', 'VPN status notification'), icon: $r('sys.symbol.bell'),
      switchRow: true, checked: this.config.notify,
      onSwitch: (next: boolean): void => this.changeSwitch('notify', next) })
      .margin({ top: 10 })
      .id('hdy-setting-notify')
    if (this.config.notify) {
      HdySetting({ label: this.text('显示实时速率', 'Show live speed'), icon: $r('sys.symbol.gauge_with_dots_needle_33percent'),
        switchRow: true, checked: this.config.noticeSpeed !== false,
        onSwitch: (value: boolean): void => this.changeSwitch('noticeSpeed', value) })
        .id('hdy-notice-rate').transition(TransitionEffect.OPACITY)
      HdySetting({ label: this.text('显示配置和节点名', 'Show profile and proxy'),
        icon: $r('sys.symbol.doc_text'), switchRow: true, checked: this.config.noticeNames === true,
        summary: this.text('名称可能出现在锁屏通知中', 'Names may appear on the lock screen'),
        onSwitch: (value: boolean): void => this.changeSwitch('noticeNames', value) })
        .id('hdy-notice-names').transition(TransitionEffect.OPACITY)
    }
    HdySetting({ label: this.text('触感反馈', 'Haptic feedback'), icon: $r('sys.symbol.hand_tap'),
      switchRow: true, checked: this.config.haptics ?? false,
      onSwitch: (next: boolean): void => this.changeSwitch('haptics', next) })
      .id('hdy-setting-haptics')
    HdySetting({ label: this.text('核心内存限制', 'Limit core memory'), icon: $r('sys.symbol.externaldrive'),
      summary: this.connected ? this.text('修改会重启核心，连接可能短暂中断', 'Changing this restarts the core and may interrupt traffic.') : '',
      switchRow: true, checked: this.config.memoryLimit ?? false,
      onSwitch: (next: boolean): void => this.changeSwitch('memory', next) })
      .id('hdy-setting-memory')
    HdySetting({ label: this.text('后台运行', 'Background operation'), icon: $r('sys.symbol.bolt'),
      onOpen: (): void => {
        this.getUIContext().showAlertDialog({
          title: this.text('后台运行', 'Background operation'),
          message: this.text('回到桌面或锁屏可保留 VPN。请勿在最近任务中划掉 Hiddify，划掉会主动断开连接。若系统限制后台活动，请在系统设置的应用启动管理中允许 Hiddify 在后台运行。',
            'Go home or lock your phone to keep the VPN active. Swiping Hiddify away disconnects it. If the system restricts it, allow background activity for Hiddify under App launch in Settings.'),
          confirm: { value: this.text('知道了', 'OK'), action: (): void => {} }
        });
      } }).id('hdy-setting-background')
    this.caption('代理与 DNS 证书库', 'Proxy and DNS certificate store')
    HdyChoice({ options: TRUST_STORES, labels: useEnglish(this.language) ? ['Chrome', 'Mozilla', 'System'] : TRUST_LABELS,
      choice: this.config.certificateStore ?? 'system',
      onPick: (key: string): void => this.choose('trust', key) })
      .id('hdy-certificate-store')
    HdyConfigKey()
    if (!this.quick && this.showOldStores) {
      HdySetting({ label: this.text('删除旧加密库', 'Delete legacy databases'), icon: $r('sys.symbol.trash'), iconTint: KILL_ROSE,
        onOpen: (): void => { this.onRemoveOldStores?.(); } })
        .id('hdy-setting-remove-old')
    }
  }

  @Builder
  tuningRows(page: string) {
    if (page === 'subscription' && this.onProfiles) {
      HdySetting({ label: this.text('管理配置文件', 'Manage profiles'), icon: $r('sys.symbol.doc_text'),
        onOpen: (): void => { this.onProfiles?.(); } })
        .id('hdy-setting-profiles')
    } else if (page === 'inbound') {
      HdyServiceMode({ config: this.config, connected: this.connected, onCommit: (next: AppSettings): void => this.publish(next),
        onOpen: (): void => this.navigate('proxyLocal') })
      HdyProxyEditor({ config: this.config, onCommit: (next: AppSettings): void => this.publish(next),
        onOpen: (lan: boolean): void => this.navigate(lan ? 'proxyLan' : 'proxyLocal') })
      this.v6()
    } else if (page === 'advanced') {
      HdySetting({ label: this.text('连接测试', 'Connection test'), icon: $r('sys.symbol.bolt'),
        onOpen: (): void => this.navigate('test') })
        .id('hdy-setting-test')
      HdySetting({ label: this.text('FilterNet 网络报告', 'FilterNet report'), icon: $r('sys.symbol.doc_text'),
        onOpen: (): void => this.navigate('filterNet') })
        .id('hdy-setting-filternet')
    }
    if (page !== 'inbound' || this.config.serviceMode !== 'proxy') {
      HdyTuning({
        config: this.config, selfBundle: this.selfBundle, inbound: page === 'inbound',
        subscription: page === 'subscription', advanced: page === 'advanced',
        onCommit: (next: AppSettings, identity?: SubscriptionIdentity): void => this.publish(next, true, identity)
      })
        .margin({ top: 10 })
    }
    if (page === 'advanced') {
      Divider().color($r('app.color.ui_divider')).margin({ top: 24, bottom: 8 })
      HdySetting({ label: this.text('恢复默认设置', 'Reset settings'), icon: $r('sys.symbol.arrow_counterclockwise'),
        onOpen: (): void => this.reset() })
        .id('hdy-setting-reset')
    }
  }

  @Builder
  optionsBody(page: string) {
    Scroll() {
      Column() {
        if (page === 'general') {
          this.generalRows()
        } else if (page === 'importSettings' || page === 'exportSettings') {
          HdySettingsTransfer({ config: this.config, importing: page === 'importSettings',
            selfBundle: this.selfBundle, connected: this.connected, onSave: this.onSave,
            onDone: this.finishImport(page) })
        } else if (page === 'kill') {
          HdyKillSwitch({ config: this.config, onCommit: (next: AppSettings): void => this.publish(next) })
        } else if (page === 'customize') {
          ForEach(QUICK_ITEMS, (item: string, index: number) => {
            HdySetting({ label: QUICK_NAMES[index], icon: $r('sys.symbol.slider_horizontal_2'),
              switchRow: true, checked: this.config.quickItems.includes(item),
              onSwitch: (next: boolean): void => this.customize(item, next) })
              .id('hdy-customize-' + item)
              .enabled(!!this.config.killSwitchInQuickSettings ||
                this.config.quickItems.length > 1 || !this.config.quickItems.includes(item))
          }, (item: string): string => item)
          HdySetting({ label: '断网保护', icon: $r('sys.symbol.lock_shield'),
            summary: this.config.killSwitch ? '保护开启时始终显示' : '',
            switchRow: true, checked: this.config.killSwitchInQuickSettings ?? false, switchTint: KILL_ROSE,
            onSwitch: (next: boolean): void => this.customize('kill', next) })
            .enabled(this.config.quickItems.length > 0)
            .id('hdy-customize-kill')
        } else if (page === 'dns') {
          HdyDnsEditor({ config: this.config, onCommit: (next: AppSettings): void => this.publish(next, true) })
        } else if (page === 'proxyLocal' || page === 'proxyLan') {
          HdyProxyDetails({ config: this.config, lan: page === 'proxyLan', connected: this.connected,
            onCommit: (next: AppSettings): void => this.publish(next) })
        } else if (page === 'sets') {
          HdyRuleSetsEditor({ config: this.config, onSave: this.onSave })
        } else if (page === 'library') {
          HdyRuleLibraryEditor({ config: this.config, onSave: this.onSave, onRulesUpdated: this.onRulesUpdated })
        } else if (page === 'tls') {
          HdyTlsEditor({ config: this.config, selfBundle: this.selfBundle,
            onCommit: (next: AppSettings): void => this.publish(next, true) })
        } else if (page === 'test' || page === 'inbound' ||
          page === 'subscription' || page === 'advanced') {
          this.tuningRows(page)
        } else if (page === 'about') {
          HdyAbout({ isCurrent: (): boolean => this.section === 'about',
            onReport: (): void => this.navigate('feedback') })
        } else if (page === 'feedback') {
          HdyFeedback({ onLogs: this.onLogs })
        } else if (page === 'cards') {
          HdyCardEditor({ initial: this.editingCard })
        } else if (this.quick) {
          this.quickRows()
        } else {
          this.rootRows()
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ bottom: 16 })
    }
    .scrollBar(BarState.Off)
    .width('100%')
    .layoutWeight(1)
    .align(Alignment.Top)
  }

  @Builder
  screen(page: string) {
    Column() {
      this.headerBar(page)
      if (this.connected && ['routing', 'dns', 'tls', 'inbound', 'chain', 'apps', 'test'].includes(page)) {
        Text('修改将应用到当前连接，可能短暂断流')
          .fontSize(14)
          .fontColor($r('app.color.ui_secondary'))
          .width('100%')
          .padding({ left: 4, bottom: 10 })
      }
      if (this.errorText.length > 0) {
        Text(this.errorText).fontSize(14).fontColor($r('app.color.ui_error')).margin({ bottom: 8 })
      }
      if (page === 'filterNet') {
        HdyFilterNet({ idle: this.idle, region: this.config.routeRegion ?? 'cn' }).layoutWeight(1)
      } else if (page === 'routing') {
        this.routingRows()
      } else if (page === 'auto') {
        HdyAutoEditor({ config: this.config, selfBundle: this.selfBundle, connected: this.connected,
          hasProfile: this.profiles.length > 0, manual: !!this.profiles[0] && this.profiles[0].selected !== AUTO_NODE,
          nodes: this.profiles[0]?.nodes ?? [], flags: this.flags, english: useEnglish(this.language),
          excluded: this.excluded, serverless: this.profiles[0]?.serverless ?? false,
          onNodes: this.onNodes, onCommit: (next: AppSettings): void => this.publish(next, true) })
          .layoutWeight(1)
      } else if (page === 'chainProfile' || page === 'chainNode') {
        HdyChainPicker({ profiles: this.profiles, page: page, selection: $chainSelection,
          onOpen: (next: string): void => this.navigate(next) }).layoutWeight(1)
      } else if (page === 'chain') {
        HdyChainEditor({ config: this.config, profiles: this.profiles, selection: $chainSelection,
          initialDirection: this.quickDirection, initialMethod: this.quickMethod,
          onOpen: (next: string): void => this.navigate(next), onProfiles: this.onProfiles, onNodes: this.onNodes,
          onCommit: (next: AppSettings): void => this.publish(next, true) })
          .layoutWeight(1)
      } else if (page === 'rule') {
        HdyRuleEditor({ initial: this.editing, sets: this.config.ruleSets ?? [],
          vpnMode: this.config.serviceMode !== 'proxy', enablingSource: this.enablingSource,
          appMode: this.config.appMode, apps: this.config.apps,
          serverless: this.profiles[0]?.serverless ?? false,
          nodes: this.profiles[0]?.nodes ?? [], chained: this.config.chainStatus === 'extra_security',
          onCommit: (rule: RouteRule): void => this.commitRule(rule) })
          .layoutWeight(1)
      } else if (page === 'group' && this.profiles.length > 0) {
        HdyRuleGroup({ config: this.config, profile: this.profiles[0], filter: this.groupFilter,
          onCommit: (next: AppSettings): void => this.publish(next, true) })
          .layoutWeight(1)
      } else if (page === 'exchange') {
        HdyRouteTransfer({ config: this.config, selfBundle: this.selfBundle, onSave: this.onSave, link: this.routeLink,
          onDone: this.finishImport(page) })
          .layoutWeight(1)
      } else if (page === 'apps') {
        HdyAppsEditor({ config: this.config, selfBundle: this.selfBundle,
          onCommit: (next: AppSettings): void => this.publish(next, true) })
          .layoutWeight(1)
      } else {
        this.optionsBody(page)
      }
    }
    .width('100%')
    .height('100%')
    .enabled(!this.pending)
    .constraintSize({ maxWidth: 720 })
    .padding({ left: this.quick ? 0 : 20, right: this.quick ? 0 : 20, bottom: this.quick ? 0 : 8 })
  }

  @Builder
  destination(page: string) {
    NavDestination() {
      this.screen(page)
    }
    .hideTitleBar(true)
    .padding({ bottom: this.insetBottom })
    .backgroundColor(this.config.theme === 'black' ? Color.Black : $r('app.color.ui_background'))
    .systemTransition(NavigationSystemTransitionType.SLIDE_RIGHT)
    .onBackPressed((): boolean => {
      if (!this.pending) {
        this.back(page);
      }
      return true;
    })
    .onShown((): void => {
      if (page === 'routing') {
        this.checkSources();
      }
    })
    .onHidden((): void => {
      if (page === 'routing') {
        this.stopSourceCheck();
      }
    })
  }

  build() {
    Navigation(this.paths) {
      Column() {
        // The tab bar belongs to the root. Removing it outside Navigation
        // would resize the outgoing Scroll and clamp its offset mid-slide.
        Stack() {
          this.screen('')
        }.width('100%').layoutWeight(1)
        if (this.rootFooter) {
          this.rootFooter()
        }
      }.width('100%').height('100%')
    }
    .mode(NavigationMode.Stack)
    .hideTitleBar(true)
    .hideToolBar(true)
    .navDestination(this.destination)
    .width('100%')
    .height('100%')
    .backgroundColor(this.config.theme === 'black' ? Color.Black : $r('app.color.ui_background'))
  }
}
