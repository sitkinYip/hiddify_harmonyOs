import { AppSettings, AUTO_MODES, BALANCER_LABELS, BALANCER_STRATEGIES, copySettings,
  defaultCheckInterval, hasCustomInterval, MODE_LABELS, needsTransferConsent, normalizeAutoMode,
  testVolume, TLS_PACKETS, TRANSFER_SIZES, transferBudget, validateSettings } from './SettingsStore';
import { HdyField, HdySetting } from './SettingsWidgets';
import { FlagInfo } from '../profiles/NodeDiagnostics';
import { matchesAutoRegions, regionSummary } from './AutoRegions';
import { HdyAutoRegionPicker } from './AutoRegionPicker';
import { localizedMode } from './Experience';

const SIZES: string[] = TRANSFER_SIZES.map((size: number): string =>
  size === 0 ? '无' : (size / 1024).toString() + ' KiB');
const PACKETS: string[] = TLS_PACKETS.map((key: string): string => key === 'tlshello' ? 'TLS Hello' : key);

function choices(labels: string[]): SelectOption[] {
  return labels.map((label: string): SelectOption => {
    const option: SelectOption = { value: label };
    return option;
  });
}

interface PickerOptions {
  id: string;
  label: string;
  options: string[];
  index: number;
  onPick: (index: number) => void;
}

@Builder
function HdyPicker($$: PickerOptions) {
  Row({ space: 8 }) {
    Text($$.label)
      .layoutWeight(1)
      .fontSize(16)
      .fontColor($r('app.color.ui_text'))
    Select(choices($$.options))
      .id($$.id)
      .accessibilityDescription($$.label)
      .selected($$.index)
      .value($$.options[$$.index])
      .fontColor($r('app.color.ui_accent'))
      .backgroundColor($r('app.color.ui_surface'))
      .constraintSize({ minHeight: 44, maxWidth: '60%' })
      .onSelect((next: number): void => {
        if (next >= 0 && next < $$.options.length) {
          $$.onPick(next);
        }
      })
  }
  .width('100%')
  .padding({ left: 4, right: 4 })
}

const STRATEGY_NAMES: string[] = BALANCER_STRATEGIES.map((key: string): string => BALANCER_LABELS[key]);

const MODE_DETAILS: Record<string, string> = {
  'lowest': '延迟改善超过容差才切换',
  'stable': '选定低延迟节点，失联后再切换',
  'spread': '按策略为新连接分配节点',
  'first-alive': '优先使用订阅首选，失联后按顺序切换',
  'gaming': '优先降低抖动，默认每分钟检测',
  'streaming': '兼顾延迟和抖动，综合表现提升 30% 才切换',
  'speed': '按实测下载速度选优，每个节点下载 512 KiB',
  'first': '固定使用订阅首选或第一个节点，不自动切换'
};

const STRATEGY_DETAILS: Record<string, string> = {
  '': '最多使用 3 个节点，明显更快的节点可以替换现有成员。',
  'pool': '按顺序选取最多 3 个可用节点，失联后再补位。',
  'round-robin': '新连接依次使用不同的可用节点。',
  'consistent-hashing': '按目标地址分配节点，尽量让同一站点使用同一出口。',
  'sticky-sessions': '同一会话尽量沿用原来的出口。',
  'lowest-delay': '新连接优先使用延迟最低的可用节点。'
};

const MODE_DETAILS_EN: Record<string, string> = {
  'lowest': 'Switch when the latency improvement exceeds the tolerance',
  'stable': 'Stay on a low-latency node until it fails',
  'spread': 'Distribute new connections according to the selected strategy',
  'first-alive': 'Try the preferred node first, then the others in order',
  'gaming': 'Minimize jitter. Checks run every minute by default',
  'streaming': 'Switch when the combined latency and jitter score improves by 30%',
  'speed': 'Compare download speeds using 512 KiB per node',
  'first': 'Use the preferred or first node without automatic failover'
};

const STRATEGY_DETAILS_EN: Record<string, string> = {
  '': 'Use up to 3 nodes. Significantly faster nodes can replace existing ones.',
  'pool': 'Use the first 3 available nodes and replace only those that fail.',
  'round-robin': 'Rotate through available nodes for new connections.',
  'consistent-hashing': 'Use the destination address to keep a site on the same exit when possible.',
  'sticky-sessions': 'Keep the same exit for each session when possible.',
  'lowest-delay': 'Prefer the lowest latency for new connections.'
};

function goalIcon(key: string): Resource {
  switch (key) {
    case 'stable': return $r('sys.symbol.lock_shield');
    case 'spread': return $r('sys.symbol.square_grid_2x2');
    case 'first-alive': return $r('sys.symbol.list_bullet');
    case 'gaming': return $r('sys.symbol.scope');
    case 'streaming': return $r('sys.symbol.tv_and_rectangle_portrait');
    case 'speed': return $r('sys.symbol.gauge_with_dots_needle_33percent');
    case 'first': return $r('sys.symbol.pin_fill');
    default: return $r('sys.symbol.bolt');
  }
}

@Component
export struct HdyAutoEditor {
  @Prop config: AppSettings;
  @Prop selfBundle: string;
  @Prop connected: boolean = false;
  @Prop hasProfile: boolean = false;
  @Prop manual: boolean = false;
  @Prop english: boolean = false;
  @Prop nodes: string[] = [];
  @Prop flags: FlagInfo[] = [];
  @Prop excluded: number[] = [];
  @Prop serverless: boolean = false;
  onNodes?: () => void;
  onCommit: (data: AppSettings) => void = (_data: AppSettings): void => {};
  @State private mode: string = 'lowest';
  @State private strategy: string = '';
  @State private regions: string[] = [];
  @State private preferSame: boolean = false;
  @State private picking: boolean = false;
  @State private transfer: boolean = false;
  @State private upload: number = 0;
  @State private download: number = 0;
  @State private interval: string = '';
  @State private custom: boolean = false;
  @State private tolerance: string = '';
  @State private errorText: string = '';

  aboutToAppear(): void {
    this.mode = normalizeAutoMode(this.config.autoMode);
    this.strategy = this.config.balancerStrategy ?? '';
    this.regions = this.config.autoRegions?.slice() ?? [];
    this.preferSame = this.config.preferSameRegion ?? false;
    this.transfer = this.config.transferCheck ?? false;
    this.upload = this.config.uploadBytes ?? 0;
    this.download = this.config.downloadBytes ?? 0;
    this.interval = this.config.intervalSec.toString();
    this.custom = hasCustomInterval(this.config);
    this.tolerance = this.config.toleranceMs.toString();
  }

  private chooseMode(key: string): void {
    if (!AUTO_MODES.includes(key) || key === this.mode) {
      return;
    }
    this.mode = key;
    this.errorText = '';
    if (!this.custom) {
      this.interval = defaultCheckInterval(key).toString();
    }
  }

  private setIntervalText(text: string, custom: boolean): void {
    // ArkUI also echoes the initial text, goal changes and resets via onChange.
    if (custom && text === this.interval) {
      return;
    }
    this.custom = custom;
    this.interval = custom ? text : defaultCheckInterval(this.mode).toString();
    this.errorText = '';
  }

  private selectedStrategy(): string {
    return this.mode === 'spread' ? this.strategy : '';
  }

  private changingMode(): boolean {
    return this.hasProfile && (normalizeAutoMode(this.config.autoMode) !== this.mode ||
      (this.mode === 'spread' && this.selectedStrategy() !== (this.config.balancerStrategy ?? '')));
  }

  private saveHint(): string {
    if (this.changingMode()) {
      if (this.english) {
        return this.connected ? 'Saving switches to Auto and reconnects.' : 'Saving switches to Auto.';
      }
      return this.connected ? '保存后切回自动选择并重新连接。' : '保存后切回自动选择。';
    }
    if (this.manual) {
      return this.english ? 'Your manual selection will stay in use.' : '保存后仍使用手选节点。';
    }
    if (this.english) {
      return this.connected ? 'Saving applies changes to the current connection.' : '';
    }
    return this.connected ? '保存后应用到当前连接。' : '';
  }

  private draft(): AppSettings {
    const next = copySettings(this.config);
    next.autoMode = this.mode;
    next.balancerStrategy = this.selectedStrategy();
    next.autoRegions = this.regions.slice();
    next.preferSameRegion = this.preferSame;
    if (this.mode === 'first') {
      if (!next.intervalCustom) {
        next.intervalSec = defaultCheckInterval(this.mode);
      }
      return next;
    }
    next.intervalSec = /^\d+$/.test(this.interval) ? Number(this.interval) : -1;
    next.intervalCustom = this.custom;
    if (this.mode === 'lowest') {
      next.toleranceMs = /^\d+$/.test(this.tolerance) ? Number(this.tolerance) : -1;
    }
    next.transferCheck = this.transfer;
    next.uploadBytes = this.upload;
    next.downloadBytes = this.download;
    return next;
  }

  private budgetText(): string {
    const bytes = testVolume(this.mode, this.transfer, this.upload, this.download);
    if (bytes === 0) {
      return this.english ? 'Both sizes are zero. No transfer test will run.' : '上传和下载均为“无”，不会进行传输测试。';
    }
    const size = bytes < 1024 * 1024 || bytes % (128 * 1024) !== 0 ? (bytes / 1024).toString() + ' KiB' :
      (bytes / (1024 * 1024)).toString() + ' MiB';
    if (this.english) {
      return (this.mode === 'speed' ? 'Up to 7 nodes, 512 KiB per download. ' : 'Up to 5 nodes. ') +
        'Each round uses up to ' + size + ' plus protocol overhead. ';
    }
    return (this.mode === 'speed' ? '最多 7 个节点，每个下载 512 KiB。' : '最多 5 个节点。') +
      '每轮最多传输 ' + size + '，另有协议开销。';
  }

  private commit(): void {
    const next = this.draft();
    this.errorText = validateSettings(next, this.selfBundle);
    if (this.errorText) {
      if (this.english) {
        this.errorText = 'Check the interval, tolerance and selected options.';
      }
      return;
    }
    if (this.hasProfile && !this.serverless && (!this.manual || this.changingMode()) &&
      !matchesAutoRegions(this.nodes, this.flags, this.regions, this.excluded)) {
      this.errorText = this.english ? 'No matching nodes. Change the regions or select a node manually.' :
        '没有符合地区限制的节点，请调整自动选择地区或手选节点';
      return;
    }
    if (!needsTransferConsent(this.config, next)) {
      this.onCommit(next);
      return;
    }
    const timing = transferBudget(next) > 0 ? (this.english ?
      'Tests run on startup and every ' + next.intervalSec + ' seconds. Mobile data may be used. ' :
      '启动时及之后每 ' + next.intervalSec + ' 秒测速，可能消耗移动数据。') : '';
    this.getUIContext().showAlertDialog({
      title: this.english ? 'Enable transfer tests?' : '确认传输测速？',
      message: this.budgetText() + timing + (this.changingMode() ? this.saveHint() : ''),
      primaryButton: { value: this.english ? 'Cancel' : '取消', action: (): void => {} },
      secondaryButton: { value: this.english ? 'Confirm' : '确认', action: (): void => this.onCommit(next) }
    });
  }

  private goalName(key: string): string {
    return this.english ? localizedMode(MODE_LABELS[key], 'en') : MODE_LABELS[key];
  }

  private goalDetail(key: string): string {
    return this.english ? MODE_DETAILS_EN[key] : MODE_DETAILS[key];
  }

  private sizes(): string[] {
    return this.english ? ['None'].concat(SIZES.slice(1)) : SIZES;
  }

  @Builder
  regionSheet() {
    HdyAutoRegionPicker({ english: this.english, initial: this.regions, nodes: this.nodes, flags: this.flags,
      excluded: this.excluded,
      onDone: (codes: string[]): void => {
        this.regions = codes;
        this.errorText = '';
        this.picking = false;
      } })
  }

  @Builder
  regionSettings() {
    HdySetting({ label: this.english ? 'Allowed regions' : '限定地区', icon: $r('sys.symbol.scope'),
      summary: regionSummary(this.regions, this.english), onOpen: (): void => { this.picking = true; } })
      .id('hdy-auto-regions')
    if (this.mode !== 'first') {
      HdySetting({ label: this.english ? 'Prefer current exit region' : '优先保持当前出口地区',
        icon: $r('sys.symbol.pin_fill'), switchRow: true, checked: this.preferSame,
        summary: this.english ? 'Switch regions only if every node in this region fails.' : '同区节点全部不可用时才换地区。',
        onSwitch: (value: boolean): void => { this.preferSame = value; } })
        .id('hdy-auto-prefer-region')
    }
    Text(this.english ? 'Only Auto on the main subscription. Manual picks, rule groups and the second subscription are unaffected.' :
      '仅用于主订阅自动选择。手选节点、独立规则组和第二订阅不受影响。')
      .fontSize(13).fontColor($r('app.color.ui_secondary')).padding({ left: 4, right: 4 })
    if (this.regions.length) {
      Text(this.english ? 'Nodes outside these regions or with unknown regions are excluded.' :
        '只选限定地区内的节点，跳过地区未知的节点。')
        .fontSize(13).fontColor($r('app.color.ui_secondary')).padding({ left: 4, right: 4, top: 4 })
    }
    Divider().color($r('app.color.ui_divider')).margin({ top: 14, bottom: 6 })
  }

  @Builder
  goal(key: string) {
    Row({ space: 14 }) {
      SymbolGlyph(goalIcon(key)).fontSize('22vp')
        .fontColor([key === this.mode ? $r('app.color.ui_accent') : $r('app.color.ui_secondary')])
        .accessibilityLevel('no')
      Column({ space: 3 }) {
        Text(this.goalName(key)).fontSize(16).fontColor($r('app.color.ui_text'))
        Text(this.goalDetail(key)).fontSize(13).fontColor($r('app.color.ui_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Radio({ value: key, group: 'hdy-auto-mode' })
        .id('hdy-choice-' + key)
        .checked(this.mode === key)
        .radioStyle({ checkedBackgroundColor: $r('app.color.ui_accent') })
        .focusable(false).accessibilityLevel('no').hitTestBehavior(HitTestMode.None)
    }
    .id('hdy-auto-mode-' + key)
    .accessibilityText((key === this.mode ? (this.english ? 'Selected, ' : '已选，') : '') +
      this.goalName(key) + (this.english ? ', ' : '，') + this.goalDetail(key))
    .width('100%')
    .constraintSize({ minHeight: 60 })
    .padding({ left: 4, right: 4, top: 9, bottom: 9 })
    .onClick((): void => this.chooseMode(key))
  }

  @Builder
  balancing() {
    Column({ space: 6 }) {
      HdyPicker({ label: this.english ? 'Strategy' : '均衡策略', options: this.english ?
        STRATEGY_NAMES.map((name: string): string => localizedMode(name, 'en')) : STRATEGY_NAMES,
        index: BALANCER_STRATEGIES.indexOf(this.strategy),
        id: 'hdy-auto-strategy',
        onPick: (index: number): void => { this.strategy = BALANCER_STRATEGIES[index]; } })
      Text(this.english ? STRATEGY_DETAILS_EN[this.strategy] : STRATEGY_DETAILS[this.strategy])
        .fontColor($r('app.color.ui_secondary')).fontSize(13)
        .padding({ left: 4, right: 4 })
    }
    .width('100%')
    .padding({ left: 36, bottom: 12 })
    .alignItems(HorizontalAlign.Start)
    .transition(TransitionEffect.OPACITY)
  }

  @Builder
  checkOptions() {
    Divider().color($r('app.color.ui_divider')).margin({ top: 8 })
    Row({ space: 8 }) {
      Text(this.english ? 'Test interval' : '测速间隔').layoutWeight(1).fontColor($r('app.color.ui_text')).fontSize(16)
      TextInput({ text: this.interval, placeholder: '30–86400' })
        .id('hdy-auto-interval')
        .type(InputType.Number).enableAutoFill(false)
        .width(96).height(46)
        .fontSize(15)
        .textAlign(TextAlign.Center)
        .backgroundColor($r('app.color.ui_surface'))
        .accessibilityDescription(this.english ? 'Test interval, 30 to 86400 seconds' : '测速间隔，30 至 86400 秒')
        .onChange((text: string): void => this.setIntervalText(text, true))
      Text(this.english ? 's' : '秒').fontColor($r('app.color.ui_secondary')).fontSize(15)
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.arrow_counterclockwise')).fontSize('20vp')
          .fontColor([$r('app.color.ui_accent')])
      }
      .id('hdy-auto-interval-default')
      .accessibilityText(this.english ? 'Reset to ' + defaultCheckInterval(this.mode) + ' seconds' :
        '恢复默认间隔，' + defaultCheckInterval(this.mode) + ' 秒')
      .height(44).width(44).backgroundColor(Color.Transparent)
      .enabled(this.custom)
      .onClick((): void => this.setIntervalText('', false))
    }
    .width('100%')
    .padding({ left: 4, top: 14, bottom: 10 })
    if (this.mode === 'lowest') {
      HdyField({ label: this.english ? 'Tolerance (0–10000 ms)' : '切换容差（0–10000 毫秒）',
        textValue: this.tolerance, numeric: true,
        onEdit: (s: string): void => { this.tolerance = s; this.errorText = ''; } })
        .id('hdy-auto-tolerance')
    } else if (this.mode === 'gaming' || this.mode === 'streaming') {
      Text(this.english ? 'Measuring jitter sends additional requests.' : '测量抖动会额外发送探测请求。')
        .fontSize(13).fontColor($r('app.color.ui_secondary')).padding({ left: 4, right: 4 })
    }
    Divider().color($r('app.color.ui_divider')).margin({ top: 16 })
    HdySetting({ label: this.mode === 'speed' ? (this.english ? 'Also test uploads' : '同时测试上传') :
      (this.english ? 'Test transfers' : '用实际传输检查服务器'),
      icon: $r('sys.symbol.arrow_left_arrow_right'), switchRow: true, checked: this.transfer,
      onSwitch: (next: boolean): void => { this.transfer = next; } })
      .id('hdy-auto-transfer')
    if (this.transfer) {
      HdyPicker({ label: this.english ? 'Upload size' : '上传大小', options: this.sizes(),
        index: TRANSFER_SIZES.indexOf(this.upload),
        id: 'hdy-auto-upload',
        onPick: (index: number): void => { this.upload = TRANSFER_SIZES[index]; } })
      if (this.mode !== 'speed') {
        HdyPicker({ label: this.english ? 'Download size' : '下载大小', options: this.sizes(),
          index: TRANSFER_SIZES.indexOf(this.download),
          id: 'hdy-auto-download',
          onPick: (index: number): void => { this.download = TRANSFER_SIZES[index]; } })
      }
    }
    if (this.transfer || this.mode === 'speed') {
      Text(this.budgetText()).fontSize(14).fontColor($r('app.color.ui_secondary'))
        .padding({ left: 4, right: 4, top: 6 })
    }
  }

  build() {
    Column({ space: 8 }) {
      Scroll() {
        Column() {
          this.regionSettings()
          Row() {
            Text(this.english ? 'Goal' : '选择目标').fontSize(14).fontColor($r('app.color.ui_accent')).layoutWeight(1)
            if (this.onNodes) {
              Button(this.english ? 'Nodes' : '节点').id('hdy-setting-nodes').height(44)
                .fontSize(15).fontColor($r('app.color.ui_accent')).backgroundColor(Color.Transparent)
                .onClick((): void => this.onNodes?.())
            }
          }
          .width('100%').padding({ left: 4 })
          Column() {
            ForEach(AUTO_MODES, (key: string) => {
              this.goal(key)
              if (key === 'spread' && this.mode === 'spread') {
                this.balancing()
              }
            }, (key: string): string => key)
          }
          .id('hdy-auto-mode').width('100%')
          if (this.mode !== 'first') {
            this.checkOptions()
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
      if (this.errorText) {
        Text(this.errorText).fontSize(14).fontColor($r('app.color.ui_error'))
      } else if (this.saveHint()) {
        Text(this.saveHint()).id('hdy-auto-save-hint').fontSize(14).fontColor($r('app.color.ui_secondary'))
      }
      Button(this.english ? 'Save' : '保存')
        .id('hdy-auto-save')
        .width('100%')
        .height(48)
        .fontColor($r('app.color.ui_control'))
        .backgroundColor($r('app.color.ui_accent'))
        .onClick((): void => this.commit())
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ bottom: 8 })
    .bindSheet($$this.picking, this.regionSheet, {
      height: SheetSize.LARGE, detents: [SheetSize.LARGE], preferType: SheetType.BOTTOM,
      showClose: false, dragBar: true,
      maskColor: $r('app.color.ui_modal_mask'), backgroundColor: $r('app.color.ui_background')
    })
  }
}

@Component
export struct HdyTlsEditor {
  @Prop config: AppSettings;
  @Prop selfBundle: string;
  onCommit: (data: AppSettings) => void = (_data: AppSettings): void => {};
  @State private fragment: boolean = false;
  @State private packetMode: string = 'tlshello';
  @State private packetSize: string = '';
  @State private sleepMs: string = '';
  @State private mixedCase: boolean = false;
  @State private pad: boolean = false;
  @State private padSize: string = '';
  @State private errorText: string = '';

  aboutToAppear(): void {
    this.fragment = this.config.tlsFragment ?? false;
    this.packetMode = this.config.tlsFragmentPackets ?? 'tlshello';
    this.packetSize = this.config.tlsFragmentSize ?? '10-30';
    this.sleepMs = this.config.tlsFragmentSleep ?? '2-8';
    this.mixedCase = this.config.tlsMixedSniCase ?? false;
    this.pad = this.config.tlsPadding ?? false;
    this.padSize = this.config.tlsPaddingSize ?? '1-1500';
  }

  private commit(): void {
    const next = copySettings(this.config);
    next.tlsFragment = this.fragment;
    if (this.fragment) {
      next.tlsFragmentPackets = this.packetMode;
      next.tlsFragmentSize = this.packetSize.trim();
      next.tlsFragmentSleep = this.sleepMs.trim();
    }
    next.tlsMixedSniCase = this.mixedCase;
    next.tlsPadding = this.pad;
    if (this.pad) {
      next.tlsPaddingSize = this.padSize.trim();
    }
    this.errorText = validateSettings(next, this.selfBundle);
    if (!this.errorText) {
      this.onCommit(next);
    }
  }

  build() {
    Column({ space: 10 }) {
      HdySetting({ label: '开启分片', icon: $r('sys.symbol.rectangle_on_rectangle'),
        switchRow: true, checked: this.fragment,
        onSwitch: (next: boolean): void => { this.fragment = next; } })
        .id('hdy-tls-fragment')
      if (this.fragment) {
        HdyPicker({ label: '分片数据包', options: PACKETS, index: TLS_PACKETS.indexOf(this.packetMode),
          id: 'hdy-tls-fragment-packets',
          onPick: (index: number): void => { this.packetMode = TLS_PACKETS[index]; } })
        HdyField({ label: '分片大小（字节）', textValue: this.packetSize, hint: '10-30',
          onEdit: (s: string): void => { this.packetSize = s; } })
        HdyField({ label: '分片延迟（毫秒）', textValue: this.sleepMs, hint: '2-8',
          onEdit: (s: string): void => { this.sleepMs = s; } })
      }
      HdySetting({ label: '混合大小写 SNI', icon: $r('sys.symbol.textformat'),
        switchRow: true, checked: this.mixedCase,
        onSwitch: (next: boolean): void => { this.mixedCase = next; } })
        .id('hdy-tls-mixed')
      HdySetting({ label: '开启填充', icon: $r('sys.symbol.lock_shield'),
        switchRow: true, checked: this.pad,
        onSwitch: (next: boolean): void => { this.pad = next; } })
        .id('hdy-tls-padding')
      if (this.pad) {
        HdyField({ label: '填充大小（字节）', textValue: this.padSize, hint: '1-1500',
          onEdit: (s: string): void => { this.padSize = s; } })
      }
      Text('适用于支持的 VLESS、VMess 和 Trojan TLS 传输。REALITY 不生效，填充需要节点已设置 uTLS 指纹。')
        .fontSize(13)
        .fontColor($r('app.color.ui_secondary'))
      if (this.errorText) {
        Text(this.errorText).fontSize(14).fontColor($r('app.color.ui_error'))
      }
      Button('确定')
        .id('hdy-tls-save')
        .width('100%')
        .height(48)
        .fontColor($r('app.color.ui_control'))
        .backgroundColor($r('app.color.ui_accent'))
        .onClick((): void => this.commit())
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
