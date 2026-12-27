import { NodesController } from './HdyNodes';
import { HdySpeedTest } from './HdySpeedTest';
import { pairRate } from './NodeRate';
import { warningLabel } from '../profiles/NodeDiagnostics';
import { SpeedPlan } from '../profiles/SpeedPlan';
import { uiMaterial } from '@kit.ArkUI';
import { AUTO_NODE, VpnProfile } from '../profiles/ProfileStore';
import { HdyNodeIcon } from './HdyNodeIcon';
import { nodeLabel } from './NodeRegion';
import { nodeMaterial } from './Material';
import { useEnglish } from '../settings/Experience';

export interface HopView {
  code: number;
  selected: number;
  active: number;
  testing: boolean;
  delays: number[];
  uploads?: number[];
  downloads?: number[];
  upgrades?: number[];
  invalid?: number[];
  excluded?: number[];
  sleeping?: number[];
}

export function emptyHop(): HopView {
  return { code: 0, selected: -1, active: -1, testing: false, delays: [] };
}

@Component
export struct HdyChainNodes {
  controller: NodesController = new NodesController();
  onInfo: (index: number) => void = (): void => {};
  @Prop profile: VpnProfile;
  @Prop selected: string;
  @Prop view: HopView;
  @Prop online: boolean;
  @Prop busy: boolean;
  @Prop types: string[] = [];
  @Prop warnings: string[] = [];
  @StorageProp('hdyLanguage') private language: string = 'system';
  @State private speed: number = -2;
  onAction: (op: string, index: number, plan?: SpeedPlan) => void = (): void => {};
  @State private query: string = '';
  @State private limit: number = 64;
  private readonly surface: uiMaterial.Material | undefined = nodeMaterial();

  aboutToAppear(): void {
    const requested = this.controller.openSpeed;
    this.controller.openSpeed = -2;
    if (this.online && requested >= 0 && requested < this.profile.nodes.length && !this.unavailable(requested)) {
      this.speed = requested;
    }
    this.controller.back = (): boolean => {
      if (this.speed === -2) {
        return false;
      }
      this.speed = -2;
      return true;
    };
  }

  aboutToDisappear(): void {
    this.controller.back = (): boolean => false;
  }

  private matches(all: boolean = false): number[] {
    const rows: number[] = [];
    const term = this.query.trim().toLowerCase();
    for (let i = 0; i < this.profile.nodes.length && (all || rows.length < this.limit); ++i) {
      if (!term || this.profile.nodes[i].toLowerCase().includes(term)) {
        rows.push(i);
      }
    }
    return rows;
  }

  private chosen(index: number): boolean {
    return this.selected === (index === -1 ? AUTO_NODE : this.profile.nodes[index]);
  }

  private unavailable(index: number): boolean {
    return !!(this.online && index >= 0 && (this.view.invalid?.includes(index) || this.view.excluded?.includes(index)));
  }

  private text(zh: string, en: string): string {
    return useEnglish(this.language) ? en : zh;
  }

  private warning(reason: string): string {
    if (!useEnglish(this.language)) {
      return warningLabel(reason);
    }
    switch (reason) {
      case 'plaintext': return 'Plaintext traffic';
      case 'no_cipher': return 'No encryption';
      case 'weak_cipher': return 'Weak encryption';
      case 'tls_insecure': return 'TLS certificate not verified';
      default: return reason ? 'Reduced security' : '';
    }
  }

  private pingLabel(): string {
    return this.view.testing ? this.text('停止', 'Stop') : this.text('测延迟', 'Ping');
  }

  private latency(index: number): string {
    if (!this.online) {
      return '';
    }
    if (this.unavailable(index)) {
      return this.text('不可用', 'Unavailable');
    }
    if (this.view.sleeping?.includes(index)) {
      return this.text('休眠', 'Sleeping');
    }
    const value = this.view.delays[index < 0 ? this.view.active : index] ?? 0;
    if (value === -1) {
      return this.text('超时', 'Timeout');
    }
    if (value === -2) {
      return this.text('检测中', 'Testing');
    }
    return value > 0 ? value + ' ms' : '—';
  }

  private autoTitle(): string {
    return this.online && this.selected === AUTO_NODE && this.profile.nodes[this.view.active] ?
      nodeLabel(this.profile.nodes[this.view.active]) : this.text('最低延迟', 'Lowest latency');
  }

  @Builder
  row(index: number) {
    Row({ space: 10 }) {
      Stack() {
        HdyNodeIcon({ label: index < 0 ? AUTO_NODE : this.profile.nodes[index], automatic: index < 0, diameter: 28 })
      }.width(44).height(48).id('hdy-hop-info-' + index)
      .accessibilityText(this.text('查看节点详情', 'Proxy details'))
      .onClick((): void => this.onInfo(index))
      Column({ space: 3 }) {
        Text(index < 0 ? this.text('自动选择', 'Automatic') : nodeLabel(this.profile.nodes[index]))
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).fontSize(16)
          .fontColor(this.chosen(index) ? $r('app.color.ui_accent') : $r('app.color.ui_text'))
        if (index >= 0 && this.types[index]) {
          Text(this.types[index].toUpperCase()).fontSize(12).fontColor($r('app.color.ui_secondary'))
        }
        if (index >= 0 && this.warnings[index]) {
          Text(this.warning(this.warnings[index])).fontSize(12).fontColor($r('app.color.ui_error'))
        }
        if (index >= 0 && this.view.upgrades?.includes(index)) {
          Text(this.text('服务器需升级', 'Server update required')).fontSize(12).fontColor($r('app.color.ui_error'))
        }
        if (index >= 0 && (this.view.downloads?.[index] || this.view.uploads?.[index])) {
          Text(pairRate(this.view.downloads?.[index], this.view.uploads?.[index], this.language))
            .fontSize(12).fontColor($r('app.color.ui_secondary')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        if (index < 0) {
          Text(this.autoTitle()).fontSize(13).fontColor($r('app.color.ui_secondary')).id('hdy-hop-active')
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      if (this.chosen(index)) {
        SymbolGlyph($r('sys.symbol.checkmark')).fontSize('18vp').fontColor([$r('app.color.ui_accent')])
      }
      if (this.online) {
        Button(this.latency(index)).height(44).constraintSize({ minWidth: 58 }).fontSize(13)
          .id('hdy-hop-ping-' + index).padding({ left: 6, right: 6 })
          .fontColor($r('app.color.ui_accent')).backgroundColor(Color.Transparent)
          .enabled(!this.busy && !this.view.testing && !this.unavailable(index))
          .onClick((): void => this.onAction('chainTest', index))
      }
    }
    .gesture(LongPressGesture().onAction((): void => {
      if (this.online && !this.view.testing && !this.busy && !this.unavailable(index)) {
        this.speed = index;
      }
    }))
    .id('hdy-hop-row-' + index).accessibilitySelected(this.chosen(index))
    .width('100%').padding({ left: 13, right: 10, top: 8, bottom: 8 })
    .constraintSize({ minHeight: 60 }).borderRadius(18)
    .enabled(!this.busy && !this.unavailable(index))
    .opacity(this.unavailable(index) ? 0.55 : 1)
    .backgroundColor(this.chosen(index) ? $r('app.color.ui_selected') : $r('app.color.ui_surface'))
    .systemMaterial(this.chosen(index) ? this.surface : undefined)
    .animation({ duration: 190, curve: Curve.EaseOut })
    .onClick((): void => {
      if (!this.chosen(index) && !this.view.testing) {
        this.onAction('chainSelect', index);
      }
    })
  }

  build() {
    Column() {
      if (this.speed >= -1 && this.online) {
        HdySpeedTest({ index: this.speed, count: this.profile.nodes.length, delays: this.view.delays,
          candidates: this.matches(true).filter((i: number): boolean => !this.unavailable(i) && !this.view.sleeping?.includes(i)),
          busy: this.busy || this.view.testing, onClose: (): void => { this.speed = -2; },
          onClear: (): void => this.onAction('chainClearSpeed', -1),
          onRun: (plan: SpeedPlan): void => {
            this.onAction('chainSpeed', this.speed, plan);
            this.speed = -2;
          } })
      } else {
        this.listing()
      }
    }.width('100%').height('100%')
  }

  @Builder
  listing() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Search({ value: this.query, placeholder: this.text('搜索节点', 'Search') })
          .id('hdy-hop-search').height(46).layoutWeight(1)
          .onChange((value: string): void => { this.query = value; this.limit = 64; })
        if (this.online) {
          if (!this.view.testing) {
            Button(this.text('带宽', 'Speed')).height(46).padding({ left: 12, right: 12 }).fontSize(15)
              .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_container'))
              .id('hdy-hop-speed').enabled(!this.busy).onClick((): void => { this.speed = -1; })
          }
          Button(this.pingLabel())
            .height(46).padding({ left: 14, right: 14 }).fontSize(15)
            .id(this.view.testing ? 'hdy-hop-stop' : 'hdy-hop-test')
            .enabled(!this.busy).backgroundColor($r('app.color.ui_container'))
            .fontColor($r('app.color.ui_accent')).systemMaterial(this.surface)
            .onClick((): void => this.onAction(this.view.testing ? 'chainCancel' : 'chainTest', -1))
        }
      }.width('100%')
      if (this.busy || this.view.testing) {
        Progress({ value: this.view.delays.filter((d: number): boolean => d > 0 || d === -1).length,
          total: Math.max(1, this.profile.nodes.length), type: ProgressType.Linear })
          .width('100%').color($r('app.color.ui_accent'))
      }
      if (this.view.code && this.online) {
        Text(this.text('节点组不可用，请重新连接', 'Proxy group unavailable. Reconnect to try again.'))
          .fontSize(14).fontColor($r('app.color.ui_error'))
      } else if (this.selected !== AUTO_NODE && !this.profile.nodes.includes(this.selected)) {
        Text(this.text('原节点已移除，请重新选择', 'The selected proxy was removed. Choose another.'))
          .fontSize(14).fontColor($r('app.color.ui_error'))
      }
      if (this.query && !this.matches().length) {
        Text(this.text('未找到节点', 'No matching proxies')).fontSize(15).fontColor($r('app.color.ui_secondary'))
      }
      List({ space: 6 }) {
        if (!this.query) {
          ListItem() {
            this.row(-1)
          }
        }
        ForEach(this.matches(), (index: number) => {
          ListItem() {
            this.row(index)
          }
        }, (index: number): string => this.profile.updatedAt + ':' + index)
      }.width('100%').layoutWeight(1).scrollBar(BarState.Off)
      .onReachEnd((): void => {
        if (this.limit < this.profile.nodes.length && this.matches().length === this.limit) {
          this.limit += 64;
        }
      })
    }.width('100%').height('100%')
  }
}
