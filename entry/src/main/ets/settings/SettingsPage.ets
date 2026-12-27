import { AppSettings, autoModeLabel, RouteRule, QUICK_ITEMS, copySettings, resetNetworkSettings, newRule, validateSettings,
  defaultIdentity, SubscriptionIdentity, copyRule, showKillSwitchQuick, routingKeys, removeStaleChoices } from './SettingsStore';
import { editableRule, FILE_LABELS, routeItems, RouteItem, RULE_ACTIONS, RULE_ACTION_NAMES, setRouteEnabled, parseProxyExpression,
  routeFilters, resetRoutes } from './RouteModel';
import { isBuiltinName } from './RuleExchange';
import { HdyRuleGroup } from './RuleGroupsEditor';
import { HdyRouteTransfer } from './RouteTransfer';
import { HdyKillSwitch, KILL_ROSE } from './KillSwitchEditor';
import { HdyRuleSetsEditor } from './RuleSetsEditor';
import { HdyRuleLibraryEditor } from './RuleLibraryEditor';
import { HdyDnsEditor } from './DnsEditor';
import { HdyConfigKey } from './HdyConfigKey';
import { routeFamily, ROUTE_FAMILIES } from './SettingsStore';
import { APP_MODES, APP_NAMES, EGRESS, EGRESS_NAMES, HdyChoice, HdySetting, RESOLVERS, RESOLVER_NAMES } from './SettingsWidgets';
import { HdyRuleEditor } from './RuleEditor';
import { HdyTuning } from './SettingsEditors';
import { HdyAppsEditor } from './AppsEditor';
import { HdyChainEditor } from './ChainEditor';
import { HdyChainQuick } from './ChainQuick';
import { HdySettingsTransfer } from './SettingsTransfer';
import { HdyLanSharing, HdyServiceMode, HdyProxyEditor, HdyProxyDetails } from './ProxyEditor';
import { HdyAutoEditor, HdyTlsEditor } from './NetworkEditors';
import { VpnProfile } from '../profiles/ProfileStore';
import { BUILTIN_FILES, regionLabel, ROUTE_NAMES, ROUTE_REGIONS, setRegionalDns } from './SettingsStore';
import { uiMaterial } from '@kit.ArkUI';
import { nodeMaterial } from '../components/Material';

const QUICK_NAMES: string[] = ['服务模式', '局域网共享', '落地代理', '前置代理',
  'IPv6 路由', '分应用路由', '绕过局域网', '默认出站', '远程 DNS', '路由规则'];
const THEME_MODES: string[] = ['system', 'light', 'dark'];
const THEME_NAMES: string[] = ['跟随系统', '浅色模式', '深色模式'];

export function parentSection(section: string, quick: boolean = false): string {
  if (section === 'proxyLocal' || section === 'proxyLan') {
    return quick ? '' : 'inbound';
  }
  if (section === 'chainProfile' || section === 'chainNode') {
    return 'chain';
  }
  if (['rule', 'sets', 'library', 'group', 'exchange'].includes(section) || (!quick && section === 'apps')) {
    return 'routing';
  }
  if (section === 'test') {
    return 'advanced';
  }
  return '';
}

@Component
export struct SettingsPage {
  @Prop config: AppSettings;
  @Prop profiles: VpnProfile[] = [];
  @Prop quick: boolean = false;
  @Prop routeLink: string = '';
  @Prop connected: boolean = false;
  @Prop showOldStores: boolean = false;
  onRemoveOldStores?: () => void;
  @Link section: string;
  onSave: (data: AppSettings, identity?: SubscriptionIdentity) => Promise<boolean> =
    async (_data: AppSettings): Promise<boolean> => false;
  onProfiles?: () => void;
  onRulesUpdated?: () => void;
  onNodes?: () => void;
  onLogs?: () => void;
  onClose?: () => void;
  @State private editing: RouteRule = newRule();
  @State private orderPreview: RouteItem[] = [];
  @State private groupFilter: string = '';
  private duplicateKey: string = '';
  private quickDirection: string = '';
  private quickMethod: string = '';
  @State private errorText: string = '';
  @State private pending: boolean = false;
  private selfBundle: string = '';
  private readonly regionSurface: uiMaterial.Material | undefined = nodeMaterial();

  aboutToAppear(): void {
    this.selfBundle = this.getUIContext().getHostContext()?.applicationInfo.name ?? 'com.sitkinyip.hiddify';
  }

  private navigate(next: string): void {
    if (next === '') {
      this.quickDirection = '';
      this.quickMethod = '';
    }
    this.routeLink = '';
    this.errorText = '';
    this.getUIContext().animateTo({ duration: 205, curve: Curve.EaseOut }, (): void => {
      this.section = next;
    });
  }

  private back(): void {
    this.navigate(parentSection(this.section, this.quick));
  }

  private openQuickChain(direction: string, method: string = ''): void {
    this.quickDirection = direction;
    this.quickMethod = method;
    this.navigate('chain');
  }

  private publish(next: AppSettings, close: boolean = false, identity?: SubscriptionIdentity): void {
    if (this.pending) {
      return;
    }
    this.errorText = validateSettings(next, this.selfBundle);
    if (this.errorText) {
      return;
    }
    this.persist(next, close, identity);
  }

  private async persist(next: AppSettings, close: boolean, identity?: SubscriptionIdentity): Promise<void> {
    const origin = this.section;
    this.pending = true;
    try {
      if (await this.onSave(next, identity) && close && this.section === origin) {
        this.back();
      }
    } catch {
      this.errorText = '设置未保存，请重试';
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
      message: '将清除自定义路由规则、应用列表和订阅设备标识，保留配置文件和断网保护设置。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: {
        value: '恢复默认', fontColor: $r('app.color.ui_error'),
        action: (): void => this.publish(resetNetworkSettings(this.config), this.section === 'advanced', defaultIdentity())
      }
    });
  }

  private edit(rule: RouteRule, duplicate: string = ''): void {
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

  private titleText(): string {
    switch (this.section) {
      case 'general': return '通用';
      case 'importSettings': return '导入设置';
      case 'exportSettings': return '导出设置';
      case 'subscription': return '订阅';
      case 'chain': return '链式代理';
      case 'kill': return '断网保护';
      case 'chainProfile': return '选择配置文件';
      case 'chainNode': return '选择节点';
      case 'tls': return 'TLS 技巧';
      case 'advanced': return '高级';
      case 'auto': return '自动选择';
      case 'test': return '连接测试';
      case 'routing': return '路由';
      case 'group': return '规则节点组';
      case 'exchange': return '导入与导出';
      case 'apps': return '分应用路由';
      case 'rule': return this.config.rules.some((rule: RouteRule): boolean =>
        rule.id === this.editing.id) ? '编辑规则' : '添加规则';
      case 'dns': return 'DNS';
      case 'sets': return '自定义规则集';
      case 'library': return '内置规则库';
      case 'inbound': return '入站';
      case 'proxyLocal':
      case 'proxyLan': return '代理连接信息';
      case 'customize': return '自定义';
      case 'about': return '关于';
      default: return '设置';
    }
  }

  @Builder
  headerBar() {
    Row({ space: 8 }) {
      if (this.section.length > 0) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.arrow_left'))
            .fontSize('21vp').fontColor([$r('app.color.ui_text')])
        }
        .width(44)
        .height(44)
        .backgroundColor(Color.Transparent)
        .accessibilityText('返回')
        .id('hdy-setting-back')
        .onClick((): void => this.back())
      }
      Text(this.quick && this.section === '' ? '快速设置' : this.titleText())
        .maxLines(1)
        .minFontSize(16).maxFontSize(this.quick && this.section.length === 0 ? 25 : 22)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.ui_text'))
        .layoutWeight(1)
      if (this.section === 'routing') {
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
      } else if (this.section === '' && this.quick) {
        Button('自定义')
          .fontSize(14)
          .height(44).padding({ left: 12, right: 12 })
          .fontColor($r('app.color.ui_accent'))
          .backgroundColor(Color.Transparent)
          .onClick((): void => this.navigate('customize'))
      } else if (this.section === '') {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.more')).fontSize('24vp').fontColor([$r('app.color.ui_text')])
        }
        .height(44)
        .width(44)
        .backgroundColor(Color.Transparent)
        .accessibilityText('更多操作')
        .id('hdy-settings-more')
        .bindMenu([
          { value: '导入设置', action: (): void => this.navigate('importSettings') },
          { value: '导出设置', action: (): void => this.navigate('exportSettings') },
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
    .padding({ left: this.section.length === 0 ? 0 : 2 })
  }

  @Builder
  caption(text: string) {
    Text(text)
      .fontColor($r('app.color.ui_accent'))
      .fontSize(14)
      .fontWeight(FontWeight.Medium)
      .width('100%')
      .padding({ top: 14, bottom: 8, left: 4 })
  }

  @Builder
  rootRows() {
    HdySetting({ label: '通用', icon: $r('sys.symbol.rectangle_on_rectangle'),
      onOpen: (): void => this.navigate('general') })
      .id('hdy-setting-general')
    HdySetting({ label: '订阅', icon: $r('sys.symbol.doc_text'),
      onOpen: (): void => this.navigate('subscription') })
      .id('hdy-setting-subscription')
    HdySetting({ label: '链式代理', icon: $r('sys.symbol.link'),
      summary: this.config.chainStatus === 'unblocker' ? '前置代理' :
        (this.config.chainStatus === 'extra_security' ? '落地代理' : ''),
      onOpen: (): void => this.navigate('chain') })
      .id('hdy-setting-chain')
    HdySetting({ label: '断网保护', icon: $r('sys.symbol.lock_shield'),
      iconTint: this.config.killSwitch ? KILL_ROSE : '',
      summary: this.config.killSwitch ? '已开启 · 代理中断时暂停联网' : '已关闭',
      onOpen: (): void => this.navigate('kill') })
      .id('hdy-setting-kill')
    HdySetting({ label: '自动选择', icon: $r('sys.symbol.wand_and_stars'),
      summary: autoModeLabel(this.config),
      onOpen: (): void => this.navigate('auto') })
      .id('hdy-setting-auto')
    HdySetting({ label: '路由', icon: $r('sys.symbol.network_acceleration'),
      onOpen: (): void => this.navigate('routing') })
      .id('hdy-setting-routing')
    HdySetting({ label: 'DNS', icon: $r('sys.symbol.externaldrive'),
      onOpen: (): void => this.navigate('dns') })
      .id('hdy-setting-dns')
    HdySetting({ label: '入站', icon: $r('sys.symbol.arrow_left_arrow_right'),
      onOpen: (): void => this.navigate('inbound') })
      .id('hdy-setting-inbound')
    HdySetting({ label: 'TLS 技巧', icon: $r('sys.symbol.lock'),
      onOpen: (): void => this.navigate('tls') })
      .id('hdy-setting-tls')
    HdySetting({ label: '高级', icon: $r('sys.symbol.slider_horizontal_2'),
      onOpen: (): void => this.navigate('advanced') })
      .id('hdy-setting-advanced')
    Divider().color($r('app.color.ui_divider')).margin({ top: 8, bottom: 8 })
    if (this.onLogs) {
      HdySetting({ label: '日志', icon: $r('sys.symbol.doc_text_badge_clock'),
        onOpen: (): void => { this.onLogs?.(); } })
        .id('hdy-setting-logs')
    }
    HdySetting({ label: '关于', icon: $r('sys.symbol.info_circle'),
      onOpen: (): void => this.navigate('about') })
      .id('hdy-setting-about')
  }

  @Builder
  appRoute() {
    HdySetting({ label: '分应用路由', icon: $r('sys.symbol.square_grid_2x2'),
      summary: this.config.appMode === 'all' ? '全部应用' :
        APP_NAMES[APP_MODES.indexOf(this.config.appMode)] + ' · ' + this.config.apps.length + ' 个应用',
      onOpen: (): void => this.navigate('apps') })
      .id('hdy-setting-apps')
  }

  @Builder
  lanRoute() {
    HdySetting({ label: '绕过局域网', icon: $r('sys.symbol.wifi'),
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
    this.caption('IPv6 路由')
    HdyChoice({ options: ROUTE_FAMILIES, labels: ['仅 IPv4', '优先 IPv4', '优先 IPv6'],
      choice: routeFamily(this.config), onPick: (mode: string): void => this.changeFamily(mode) })
      .id('hdy-setting-ipv6')
  }

  @Builder
  dnsChoice() {
    this.caption('远程 DNS')
    HdyChoice({ options: RESOLVERS, labels: RESOLVER_NAMES, choice: this.config.dns,
      onPick: (key: string): void => this.choose('dns', key) })
  }

  @Builder
  outboundChoice() {
    this.caption('默认出站')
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
          HdySetting({ label: '内置规则库', icon: $r('sys.symbol.arrow_clockwise'),
            summary: !this.config.ruleUpdateHours ? '手动更新' :
              (this.config.ruleUpdateHours === 24 ? '每天更新' : '每 ' + this.config.ruleUpdateHours / 24 + ' 天更新'),
            onOpen: (): void => this.navigate('library') }).id('hdy-setting-library')
          HdySetting({ label: '自定义规则集', icon: $r('sys.symbol.doc_text'),
            summary: this.config.ruleSets?.length ? this.config.ruleSets.length + ' 个自定义规则集' : '导入 JSON 或 SRS',
            onOpen: (): void => this.navigate('sets') }).id('hdy-setting-sets')
          Divider().color($r('app.color.ui_divider')).margin({ top: 10 })
          this.caption('路由规则')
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
      }, (rule: RouteItem): string => rule.key + (rule.enabled ? '1' : '0') + rule.name + this.summaryText(rule))
      .onMove((from: number, to: number): void => this.move(from, to))
      ListItem() {
        Column() {
          Divider().color($r('app.color.ui_divider')).margin({ top: 10 })
          if (this.profiles.length > 0 && routeFilters(this.config).length) {
            this.caption('规则节点组')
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

  @Builder
  quickRows() {
    if (this.config.quickItems.includes('mode')) {
      HdyServiceMode({ config: this.config, connected: this.connected, onCommit: (next: AppSettings): void => this.publish(next),
        onOpen: (): void => this.navigate('proxyLocal') })
    }
    if (this.config.quickItems.includes('share')) {
      HdyLanSharing({ config: this.config, onCommit: (next: AppSettings): void => this.publish(next),
        onOpen: (): void => this.navigate('proxyLan') })
    }
    if (this.config.quickItems.includes('extra')) {
      HdyChainQuick({ config: this.config, profiles: this.profiles, chainSide: 'extra_security',
        onOpen: (): void => this.openQuickChain('extra_security'),
        onMethod: (method: string): void => this.openQuickChain('extra_security', method),
        onCommit: (next: AppSettings): void => this.publish(next) })
    }
    if (this.config.quickItems.includes('unblocker')) {
      HdyChainQuick({ config: this.config, profiles: this.profiles, chainSide: 'unblocker',
        onOpen: (): void => this.openQuickChain('unblocker'),
        onMethod: (method: string): void => this.openQuickChain('unblocker', method),
        onCommit: (next: AppSettings): void => this.publish(next) })
    }
    if (this.config.quickItems.includes('ipv6')) {
      this.v6()
    }
    if (this.config.quickItems.includes('apps')) {
      this.appRoute()
    }
    if (this.config.quickItems.includes('lan')) {
      this.lanRoute()
    }
    if (this.config.quickItems.includes('final')) {
      this.outboundChoice()
    }
    if (this.config.quickItems.includes('dns')) {
      this.dnsChoice()
    }
    if (this.config.quickItems.includes('rules')) {
      HdySetting({ label: '路由规则', icon: $r('sys.symbol.list_bullet'),
        summary: this.config.rules.length ? this.config.rules.length + ' 条' : '',
        onOpen: (): void => this.navigate('routing') })
        .id('hdy-quick-routing')
    }
    if (showKillSwitchQuick(this.config)) {
      if (this.config.quickItems.length > 0) {
        Divider().color($r('app.color.ui_divider')).margin({ top: 8, bottom: 8 })
      }
      HdyKillSwitch({ config: this.config, quick: true, onCommit: (next: AppSettings): void => this.publish(next) })
    }
  }

  @Builder
  generalRows() {
    this.caption('主题模式')
    HdyChoice({ options: THEME_MODES, labels: THEME_NAMES, choice: this.config.theme,
      onPick: (key: string): void => this.choose('theme', key) })
    HdySetting({ label: 'VPN 状态通知', icon: $r('sys.symbol.bell'),
      switchRow: true, checked: this.config.notify,
      onSwitch: (next: boolean): void => this.changeSwitch('notify', next) })
      .margin({ top: 10 })
      .id('hdy-setting-notify')
    HdySetting({ label: '触感反馈', icon: $r('sys.symbol.hand_tap'),
      switchRow: true, checked: this.config.haptics ?? false,
      onSwitch: (next: boolean): void => this.changeSwitch('haptics', next) })
      .id('hdy-setting-haptics')
    HdyConfigKey()
    if (!this.quick && this.showOldStores) {
      HdySetting({ label: '删除旧加密库', icon: $r('sys.symbol.trash'), iconTint: KILL_ROSE,
        onOpen: (): void => { this.onRemoveOldStores?.(); } })
        .id('hdy-setting-remove-old')
    }
  }

  @Builder
  tuningRows() {
    if (this.section === 'subscription' && this.onProfiles) {
      HdySetting({ label: '管理配置文件', icon: $r('sys.symbol.doc_text'),
        onOpen: (): void => { this.onProfiles?.(); } })
        .id('hdy-setting-profiles')
    } else if (this.section === 'inbound') {
      HdyServiceMode({ config: this.config, connected: this.connected, onCommit: (next: AppSettings): void => this.publish(next),
        onOpen: (): void => this.navigate('proxyLocal') })
      HdyProxyEditor({ config: this.config, onCommit: (next: AppSettings): void => this.publish(next),
        onOpen: (lan: boolean): void => this.navigate(lan ? 'proxyLan' : 'proxyLocal') })
      this.v6()
    } else if (this.section === 'advanced') {
      HdySetting({ label: '连接测试', icon: $r('sys.symbol.bolt'),
        onOpen: (): void => this.navigate('test') })
        .id('hdy-setting-test')
    }
    if (this.section !== 'inbound' || this.config.serviceMode !== 'proxy') {
      HdyTuning({
        config: this.config, selfBundle: this.selfBundle, inbound: this.section === 'inbound',
        subscription: this.section === 'subscription', advanced: this.section === 'advanced',
        onCommit: (next: AppSettings, identity?: SubscriptionIdentity): void => this.publish(next, true, identity)
      })
        .margin({ top: 10 })
    }
    if (this.section === 'advanced') {
      Divider().color($r('app.color.ui_divider')).margin({ top: 24, bottom: 8 })
      HdySetting({ label: '恢复默认设置', icon: $r('sys.symbol.arrow_counterclockwise'),
        onOpen: (): void => this.reset() })
        .id('hdy-setting-reset')
    }
  }

  @Builder
  aboutRows() {
    Column({ space: 10 }) {
      Image($r('app.media.hdy_logo')).width(68).height(68)
      Text('Hiddify').fontSize(22).fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_text'))
      Text('HarmonyOS · Hiddify Core v6.2.1').fontSize(14).fontColor($r('app.color.ui_secondary'))
    }
    .width('100%')
    .padding({ top: 24, bottom: 24 })
  }

  @Builder
  optionsBody() {
    Scroll() {
      Column() {
        if (this.section === 'general') {
          this.generalRows()
        } else if (this.section === 'importSettings' || this.section === 'exportSettings') {
          HdySettingsTransfer({ config: this.config, importing: this.section === 'importSettings',
            selfBundle: this.selfBundle, connected: this.connected, onSave: this.onSave,
            onDone: (): void => this.back() })
        } else if (this.section === 'kill') {
          HdyKillSwitch({ config: this.config, onCommit: (next: AppSettings): void => this.publish(next) })
        } else if (this.section === 'customize') {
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
        } else if (this.section === 'dns') {
          HdyDnsEditor({ config: this.config, onCommit: (next: AppSettings): void => this.publish(next, true) })
        } else if (this.section === 'proxyLocal' || this.section === 'proxyLan') {
          HdyProxyDetails({ config: this.config, lan: this.section === 'proxyLan', connected: this.connected,
            onCommit: (next: AppSettings): void => this.publish(next) })
        } else if (this.section === 'sets') {
          HdyRuleSetsEditor({ config: this.config, onSave: this.onSave })
        } else if (this.section === 'library') {
          HdyRuleLibraryEditor({ config: this.config, onSave: this.onSave, onRulesUpdated: this.onRulesUpdated })
        } else if (this.section === 'tls') {
          HdyTlsEditor({ config: this.config, selfBundle: this.selfBundle,
            onCommit: (next: AppSettings): void => this.publish(next, true) })
        } else if (this.section === 'test' || this.section === 'inbound' ||
          this.section === 'subscription' || this.section === 'advanced') {
          this.tuningRows()
        } else if (this.section === 'about') {
          this.aboutRows()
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

  build() {
    Column() {
      this.headerBar()
      if (this.connected && ['routing', 'dns', 'tls', 'inbound', 'chain', 'apps', 'test'].includes(this.section)) {
        Text('修改将应用到当前连接，可能短暂断流')
          .fontSize(14)
          .fontColor($r('app.color.ui_secondary'))
          .width('100%')
          .padding({ left: 4, bottom: 10 })
      }
      if (this.errorText.length > 0) {
        Text(this.errorText).fontSize(14).fontColor($r('app.color.ui_error')).margin({ bottom: 8 })
      }
      if (this.section === 'routing') {
        this.routingRows()
      } else if (this.section === 'auto') {
        HdyAutoEditor({ config: this.config, selfBundle: this.selfBundle, connected: this.connected,
          hasProfile: this.profiles.length > 0,
          onNodes: this.onNodes, onCommit: (next: AppSettings): void => this.publish(next, true) })
          .layoutWeight(1)
      } else if (this.section === 'chain' || this.section === 'chainProfile' || this.section === 'chainNode') {
        HdyChainEditor({ config: this.config, profiles: this.profiles, page: this.section,
          initialDirection: this.quickDirection, initialMethod: this.quickMethod,
          onOpen: (page: string): void => this.navigate(page), onProfiles: this.onProfiles, onNodes: this.onNodes,
          onCommit: (next: AppSettings): void => this.publish(next, true) })
          .layoutWeight(1)
      } else if (this.section === 'rule') {
        HdyRuleEditor({ initial: this.editing, sets: this.config.ruleSets ?? [],
          nodes: this.profiles[0]?.nodes ?? [], chained: this.config.chainStatus === 'extra_security',
          onCommit: (rule: RouteRule): void => this.commitRule(rule) })
          .layoutWeight(1)
      } else if (this.section === 'group' && this.profiles.length > 0) {
        HdyRuleGroup({ config: this.config, profile: this.profiles[0], filter: this.groupFilter,
          onCommit: (next: AppSettings): void => this.publish(next, true) })
          .layoutWeight(1)
      } else if (this.section === 'exchange') {
        HdyRouteTransfer({ config: this.config, selfBundle: this.selfBundle, onSave: this.onSave, link: this.routeLink,
          onDone: (): void => this.back() })
          .layoutWeight(1)
      } else if (this.section === 'apps') {
        HdyAppsEditor({ config: this.config, selfBundle: this.selfBundle,
          onCommit: (next: AppSettings): void => this.publish(next, true) })
          .layoutWeight(1)
      } else {
        this.optionsBody()
      }
    }
    .width('100%')
    .height('100%')
    .enabled(!this.pending)
    .constraintSize({ maxWidth: 720 })
    .padding({ left: this.quick ? 0 : 20, right: this.quick ? 0 : 20, bottom: this.quick ? 0 : 8 })
  }
}
