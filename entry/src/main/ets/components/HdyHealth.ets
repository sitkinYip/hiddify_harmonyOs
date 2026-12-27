import { uiMaterial } from '@kit.ArkUI';
import { NodeView } from '../profiles/NodeSession';
import { AUTO_NODE, bestNode, VpnProfile } from '../profiles/ProfileStore';
import { eligibleDelays, failedPool, infoError, InfoReply, NodeInfo, statusDelay } from '../profiles/NodeDiagnostics';
import { AppSettings, autoModeLabel } from '../settings/SettingsStore';
import { HdyPsiphonRegion } from '../settings/ChainProvider';
import { nodeLabel } from './NodeRegion';
import { nodeMaterial } from './Material';

@Component
export struct HdyHealth {
  @Prop groupLabel: string = '';
  @Prop profile: VpnProfile;
  @Prop view: NodeView;
  @Prop @Watch('start') online: boolean;
  @Prop @Watch('start') foreground: boolean;
  @Prop @Watch('start') current: number;
  @Prop config: AppSettings;
  @Prop problem: string;
  @Prop busy: boolean;
  onCheck: () => void = (): void => {};
  onFast: () => void = (): void => {};
  onNodes: () => void = (): void => {};
  onChain: (open: boolean) => void = (_open: boolean): void => {};
  onRegion: (region: string) => void = (_region: string): void => {};
  request: (op: string, index: number) => Promise<InfoReply> =
    (_op: string, _index: number): Promise<InfoReply> => Promise.resolve({ code: 19 } as InfoReply);
  @State private hop: NodeInfo | undefined = undefined;
  @State private errorText: string = '';
  @State private testing: boolean = false;
  @State private slow: boolean = false;
  private since: number = 0;
  private timer: number = -1;
  private serial: number = 0;
  private readonly surface: uiMaterial.Material | undefined = nodeMaterial();

  aboutToAppear(): void {
    this.start();
  }

  aboutToDisappear(): void {
    this.serial++;
    clearTimeout(this.timer);
    if (this.testing) {
      this.request('inspectCancel', this.current);
    }
  }

  private linked(): boolean {
    return !!this.config.chainStatus && this.config.chainStatus !== 'off';
  }

  private start(): void {
    clearTimeout(this.timer);
    this.serial++;
    this.testing = false;
    this.slow = false;
    this.hop = undefined;
    this.errorText = '';
    this.since = Date.now();
    if (this.online && this.foreground && this.linked() && this.current >= 0) {
      this.load('metadata');
    }
  }

  private async load(op: string): Promise<void> {
    const serial = ++this.serial;
    clearTimeout(this.timer);
    if (op === 'hopTest' || op === 'providerSearch') {
      this.testing = true;
      this.slow = false;
      this.since = Date.now();
      this.errorText = '';
    }
    this.showResult(serial, await this.request(op, this.current));
  }

  private showResult(serial: number, result: InfoReply): void {
    if (serial !== this.serial) {
      return;
    }
    if (result.code !== 0 || !result.meta) {
      this.testing = false;
      this.errorText = infoError(result.code);
      return;
    }
    this.hop = result.meta;
    let running = result.meta.running;
    if (running || result.meta.hop === 'pending') {
      const elapsed = Date.now() - this.since;
      if (elapsed >= 60000) {
        this.errorText = '链路检测超时';
        running = false;
      } else {
        this.slow = elapsed >= 15000;
        this.timer = setTimeout((): void => { this.load('metadata'); }, 850);
      }
    }
    this.testing = running;
  }

  private fastest(): number {
    return bestNode(eligibleDelays(this.view.values.delays, this.view.sleeping, this.view.excluded));
  }

  private delay(): number {
    return this.view.values.delays[this.current] ?? 0;
  }

  private down(): boolean {
    return failedPool(eligibleDelays(this.view.values.delays, this.view.sleeping, this.view.excluded),
      this.profile.nodes.length, this.view.testing);
  }

  private chainIssue(): boolean {
    return !!this.errorText || this.hop?.hop === 'failed' || this.hop?.hop === 'blocked';
  }

  private bad(): boolean {
    return !!this.problem || this.down() || this.delay() === -1 || this.chainIssue();
  }

  private summary(): string {
    if (this.problem) {
      return this.problem;
    }
    if (this.down()) {
      return '没有可用节点';
    }
    if (this.config.chainStatus === 'unblocker' && (this.chainIssue() || this.hop?.hop !== 'ready')) {
      return this.chainIssue() ? '前置代理未就绪' : '等待前置代理';
    }
    if (this.delay() === -1) {
      return '当前节点无响应';
    }
    if (this.chainIssue()) {
      return '落地代理未就绪';
    }
    if (!this.online) {
      return '等待隧道验证';
    }
    if (this.current < 0) {
      return '等待分配节点';
    }
    if (this.testing || this.delay() === -2) {
      return '正在检查连接';
    }
    if (this.linked() && this.hop?.hop !== 'ready') {
      return '等待链式代理';
    }
    return '连接正常';
  }

  private member(index: number): string {
    const name = this.profile.nodes[index];
    return name ? nodeLabel(name) + ' · ' + statusDelay(this.view.values.delays[index]) : '等待分配';
  }

  private hopDetail(): string {
    if (!this.linked()) {
      return '已关闭';
    }
    if (this.errorText) {
      return this.errorText;
    }
    if (this.slow && (this.testing || this.hop?.hop === 'pending')) {
      return '连接较慢';
    }
    const name = this.groupLabel ? nodeLabel(this.groupLabel) : this.config.chainNode ? nodeLabel(this.config.chainNode) :
      (this.hop?.hopType || this.config.chainMode || '').toUpperCase();
    let state: string = '正在连接';
    switch (this.hop?.hop) {
      case 'ready': state = this.hop.hopDelay > 0 ? this.hop.hopDelay + ' ms' : '已就绪'; break;
      case 'failed': state = '无响应'; break;
      case 'blocked': state = '等待上一跳'; break;
      case 'pending': state = this.testing ? '检测中' : '等待检测'; break;
    }
    return name ? name + ' · ' + state : state;
  }

  private stepLabel(key: string): string {
    if (key === 'hop') {
      return this.config.chainStatus === 'unblocker' ? '前置代理' : '落地代理';
    }
    if (key === 'fastest' || (this.profile.selected === AUTO_NODE && this.current === this.fastest() &&
      this.current >= 0 && (this.config.autoMode ?? 'lowest') === 'lowest')) {
      return '最快节点';
    }
    return this.profile.selected === AUTO_NODE ?
      (this.view.distributed ? '最近分配 · ' : '') + autoModeLabel(this.config) : '所选节点';
  }

  private stepFailed(key: string): boolean {
    return key === 'hop' ? this.chainIssue() : key === 'chosen' && this.delay() === -1;
  }

  @Builder
  step(icon: Resource, key: string) {
    Row({ space: 14 }) {
      Stack() {
        Circle().width(38).height(38).fill($r('app.color.ui_container'))
        SymbolGlyph(icon).fontSize('20vp')
          .fontColor([this.stepFailed(key) ? $r('app.color.ui_error') : $r('app.color.ui_accent')])
      }
      Column({ space: 5 }) {
        Text(this.stepLabel(key)).fontSize(16).fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_text'))
        Text(key === 'hop' ? this.hopDetail() : this.member(key === 'chosen' ? this.current : this.fastest()))
          .fontSize(13).fontColor(this.stepFailed(key) ? $r('app.color.ui_error') : $r('app.color.ui_secondary'))
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      if (key === 'hop') {
        Toggle({ type: ToggleType.Switch, isOn: this.linked() }).hitTestBehavior(HitTestMode.None)
      } else {
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize('15vp').fontColor([$r('app.color.ui_secondary')])
      }
    }
    .width('100%').constraintSize({ minHeight: 72 }).padding({ top: 8, bottom: 8 })
    .accessibilityGroup(true).id('hdy-health-' + key)
    .onClick((): void => {
      if (key === 'hop') {
        this.onChain(false);
      } else {
        this.onNodes();
      }
    })
  }

  @Builder
  chain() {
    this.step($r('sys.symbol.network_acceleration'), 'hop')
    if (this.linked()) {
      Row({ space: 8 }) {
        Button('更改').height(44).backgroundColor(Color.Transparent).fontColor($r('app.color.ui_accent'))
          .id('hdy-health-change').onClick((): void => this.onChain(true))
        Button(this.config.chainStatus === 'unblocker' ? '检测第一跳' : '检测完整链路')
          .height(44).backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
          .enabled(this.online && !this.testing && this.current >= 0)
          .id('hdy-hop-test').onClick((): void => { this.load('hopTest'); })
      }.padding({ left: 44 })
      if (this.config.chainMode === 'psiphon') {
        Row({ space: 8 }) {
          Text('服务器地区').fontSize(15).fontColor($r('app.color.ui_text')).layoutWeight(1)
          HdyPsiphonRegion(this.config.psiphonRegion ?? '', this.onRegion)
        }.width('100%').padding({ left: 44 }).enabled(!this.busy && !this.testing)
      }
      if (this.online && this.hop?.deepSearch) {
        Button('深度搜索').fontColor($r('app.color.ui_accent')).height(44)
          .backgroundColor($r('app.color.ui_container')).systemMaterial(this.surface)
          .id('hdy-health-deep').enabled(!this.busy && !this.testing)
          .onClick((): void => { this.load('providerSearch'); })
      }
    }
  }

  build() {
    Column({ space: 12 }) {
      Scroll() {
        Column({ space: 6 }) {
          Row({ space: 12 }) {
            if (!this.bad() && (this.testing || !this.online || this.current < 0 || this.delay() === -2 ||
              (this.linked() && this.hop?.hop !== 'ready'))) {
              LoadingProgress().color($r('app.color.ui_accent')).width(26).height(26)
            } else {
              SymbolGlyph(this.bad() ? $r('sys.symbol.xmark_circle_fill') : $r('sys.symbol.checkmark_circle_fill'))
                .fontSize('26vp').fontColor([this.bad() ? $r('app.color.ui_error') : $r('app.color.ui_accent')])
            }
            Text(this.summary()).id('hdy-health-summary').fontSize(18).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.ui_text')).layoutWeight(1)
          }.width('100%').padding(18).borderRadius(18)
          .backgroundColor(this.surface ? Color.Transparent : $r('app.color.ui_container')).systemMaterial(this.surface)
          .animation({ duration: 250, curve: Curve.EaseOut })
          if (this.config.chainStatus === 'unblocker') {
            this.chain()
          }
          if (this.fastest() >= 0 && this.fastest() !== this.current &&
            (this.profile.selected === AUTO_NODE || this.delay() === -1)) {
            this.step($r('sys.symbol.bolt_fill'), 'fastest')
          }
          this.step($r('sys.symbol.paperplane'), 'chosen')
          if (this.fastest() >= 0 && this.delay() === -1 &&
            (this.profile.selected !== AUTO_NODE || (this.config.autoMode ?? 'lowest') !== 'lowest')) {
            Button('切换到最快节点').id('hdy-use-fastest').height(44).margin({ left: 52 })
              .enabled(!this.busy && !this.view.testing)
              .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_container'))
              .onClick((): void => this.onFast())
          }
          if (this.config.chainStatus !== 'unblocker') {
            this.chain()
          }
        }.width('100%').alignItems(HorizontalAlign.Start)
      }.layoutWeight(1).width('100%').scrollBar(BarState.Off)
      Row({ space: 10 }) {
        Button('选择节点').height(46).layoutWeight(1).id('hdy-health-nodes')
          .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_container'))
          .onClick((): void => this.onNodes())
        Button(this.view.testing ? '停止测速' : '重新检测').height(46).layoutWeight(1)
          .fontColor($r('app.color.ui_control')).backgroundColor($r('app.color.ui_accent'))
          .enabled(this.online && !this.busy).id('hdy-health-check')
          .onClick((): void => {
            if (!this.view.testing && this.linked() && !this.testing && this.current >= 0) {
              this.load('hopTest');
            }
            this.onCheck();
          })
      }.width('100%')
    }.width('100%').height('100%')
  }
}
