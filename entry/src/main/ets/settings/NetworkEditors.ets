import { AppSettings, AUTO_MODES, BALANCER_LABELS, BALANCER_STRATEGIES, copySettings,
  defaultCheckInterval, hasCustomInterval, MODE_LABELS, needsTransferConsent, normalizeAutoMode,
  testVolume, TLS_PACKETS, TRANSFER_SIZES, transferBudget, validateSettings } from './SettingsStore';
import { HdyField, HdySetting } from './SettingsWidgets';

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
  onNodes?: () => void;
  onCommit: (data: AppSettings) => void = (_data: AppSettings): void => {};
  @State private mode: string = 'lowest';
  @State private strategy: string = '';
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

  private manualRequired(): boolean {
    return this.changingMode() && this.config.chainStatus === 'extra_security' &&
      (this.config.chainMode ?? 'profile') !== 'profile';
  }

  private saveHint(): string {
    if (this.manualRequired()) {
      return '服务商作为出口时必须手动选择主节点，请先更改链式代理。';
    }
    if (this.changingMode()) {
      return this.connected ? '保存后切回自动选择并重新连接。' : '保存后切回自动选择。';
    }
    return this.connected ? '保存后应用到当前连接。' : '';
  }

  private draft(): AppSettings {
    const next = copySettings(this.config);
    next.autoMode = this.mode;
    next.balancerStrategy = this.selectedStrategy();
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
      return '上传和下载均为“无”，不会进行传输测试。';
    }
    const size = bytes < 1024 * 1024 || bytes % (128 * 1024) !== 0 ? (bytes / 1024).toString() + ' KiB' :
      (bytes / (1024 * 1024)).toString() + ' MiB';
    return (this.mode === 'speed' ? '最多 7 个节点，每个下载 512 KiB。' : '最多 5 个节点。') +
      '每轮最多传输 ' + size + '，另有协议开销。';
  }

  private commit(): void {
    if (this.manualRequired()) {
      return;
    }
    const next = this.draft();
    this.errorText = validateSettings(next, this.selfBundle);
    if (this.errorText) {
      return;
    }
    if (!needsTransferConsent(this.config, next)) {
      this.onCommit(next);
      return;
    }
    const timing = transferBudget(next) > 0 ?
      '启动时及之后每 ' + next.intervalSec + ' 秒测速，可能消耗移动数据。' : '';
    this.getUIContext().showAlertDialog({
      title: '确认传输测速？',
      message: this.budgetText() + timing + (this.changingMode() ? this.saveHint() : ''),
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '确认', action: (): void => this.onCommit(next) }
    });
  }

  @Builder
  goal(key: string) {
    Row({ space: 14 }) {
      SymbolGlyph(goalIcon(key)).fontSize('22vp')
        .fontColor([key === this.mode ? $r('app.color.ui_accent') : $r('app.color.ui_secondary')])
        .accessibilityLevel('no')
      Column({ space: 3 }) {
        Text(MODE_LABELS[key]).fontSize(16).fontColor($r('app.color.ui_text'))
        Text(MODE_DETAILS[key]).fontSize(13).fontColor($r('app.color.ui_secondary'))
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
    .accessibilityText((key === this.mode ? '已选，' : '') + MODE_LABELS[key] + '，' + MODE_DETAILS[key])
    .width('100%')
    .constraintSize({ minHeight: 60 })
    .padding({ left: 4, right: 4, top: 9, bottom: 9 })
    .onClick((): void => this.chooseMode(key))
  }

  @Builder
  balancing() {
    Column({ space: 6 }) {
      HdyPicker({ label: '均衡策略', options: STRATEGY_NAMES, index: BALANCER_STRATEGIES.indexOf(this.strategy),
        id: 'hdy-auto-strategy',
        onPick: (index: number): void => { this.strategy = BALANCER_STRATEGIES[index]; } })
      Text(STRATEGY_DETAILS[this.strategy]).fontColor($r('app.color.ui_secondary')).fontSize(13)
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
      Text('测速间隔').layoutWeight(1).fontColor($r('app.color.ui_text')).fontSize(16)
      TextInput({ text: this.interval, placeholder: '30–86400' })
        .id('hdy-auto-interval')
        .type(InputType.Number).enableAutoFill(false)
        .width(96).height(46)
        .fontSize(15)
        .textAlign(TextAlign.Center)
        .backgroundColor($r('app.color.ui_surface'))
        .accessibilityDescription('测速间隔，30 至 86400 秒')
        .onChange((text: string): void => this.setIntervalText(text, true))
      Text('秒').fontColor($r('app.color.ui_secondary')).fontSize(15)
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.arrow_counterclockwise')).fontSize('20vp')
          .fontColor([$r('app.color.ui_accent')])
      }
      .id('hdy-auto-interval-default')
      .accessibilityText('恢复默认间隔，' + defaultCheckInterval(this.mode) + ' 秒')
      .height(44).width(44).backgroundColor(Color.Transparent)
      .enabled(this.custom)
      .onClick((): void => this.setIntervalText('', false))
    }
    .width('100%')
    .padding({ left: 4, top: 14, bottom: 10 })
    if (this.mode === 'lowest') {
      HdyField({ label: '切换容差（0–10000 毫秒）', textValue: this.tolerance, numeric: true,
        onEdit: (s: string): void => { this.tolerance = s; this.errorText = ''; } })
        .id('hdy-auto-tolerance')
    } else if (this.mode === 'gaming' || this.mode === 'streaming') {
      Text('测量抖动会额外发送探测请求。')
        .fontSize(13).fontColor($r('app.color.ui_secondary')).padding({ left: 4, right: 4 })
    }
    Divider().color($r('app.color.ui_divider')).margin({ top: 16 })
    HdySetting({ label: this.mode === 'speed' ? '同时测试上传' : '用实际传输检查服务器',
      icon: $r('sys.symbol.arrow_left_arrow_right'), switchRow: true, checked: this.transfer,
      onSwitch: (next: boolean): void => { this.transfer = next; } })
      .id('hdy-auto-transfer')
    if (this.transfer) {
      HdyPicker({ label: '上传大小', options: SIZES, index: TRANSFER_SIZES.indexOf(this.upload),
        id: 'hdy-auto-upload',
        onPick: (index: number): void => { this.upload = TRANSFER_SIZES[index]; } })
      if (this.mode !== 'speed') {
        HdyPicker({ label: '下载大小', options: SIZES, index: TRANSFER_SIZES.indexOf(this.download),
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
          Row() {
            Text('选择目标').fontSize(14).fontColor($r('app.color.ui_accent')).layoutWeight(1)
            if (this.onNodes) {
              Button('节点').id('hdy-setting-nodes').height(44)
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
      Button('保存')
        .id('hdy-auto-save')
        .enabled(!this.manualRequired())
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
