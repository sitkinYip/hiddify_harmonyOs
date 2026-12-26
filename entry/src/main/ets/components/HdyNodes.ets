import { uiMaterial } from '@kit.ArkUI';
import { AUTO_NODE, bestNode, VpnProfile } from '../profiles/ProfileStore';
import { NodeView } from '../profiles/NodeSession';
import { displaySize } from './HdyProfileCard';
import { HdyNodeIcon } from './HdyNodeIcon';
import { nodeLabel } from './NodeRegion';
import { eligibleDelays, FlagInfo, flagFor } from '../profiles/NodeDiagnostics';
import { nodeMaterial, USE_FLAT_PANELS } from './Material';
import { keepLabel, keepSettings, KeepTop, toggleKeep } from '../profiles/KeepTop';
import { HdyKeepTop } from './HdyKeepTop';

export class NodesController {
  back: () => boolean = (): boolean => false;
}

class HdyNodesSource implements IDataSource {
  private items: number[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): number {
    return this.items[index];
  }

  replace(items: number[]): void {
    this.items = items;
    this.listeners.forEach((listener: DataChangeListener): void => listener.onDataReloaded());
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    this.listeners.push(listener);
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const index = this.listeners.indexOf(listener);
    if (index >= 0) {
      this.listeners.splice(index, 1);
    }
  }
}

const ORDERS: string[] = ['原始顺序', '名称', '延迟', '下载速度', '上传速度'];

function rank(value: number, ascending: boolean): number {
  return value > 0 ? (ascending ? value : -value) : (value === -1 ? 2e12 : 1e12);
}

function rate(value: number): string {
  return value > 0 ? displaySize(value) + '/s' : (value === -2 ? '…' : '—');
}

@Component
export struct HdyNodes {
  @Prop @Watch('refresh') profile: VpnProfile;
  @Prop online: boolean = false;
  controller: NodesController = new NodesController();
  onKeep: (profile: VpnProfile, value: KeepTop) => Promise<boolean> = async (): Promise<boolean> => false;
  @Prop autoLabel: string;
  @Prop lowest: boolean;
  @Prop @Watch('refresh') protocols: string[];
  @Prop @Watch('refresh') view: NodeView;
  @Prop switching: number;
  @Prop flags: FlagInfo[] = [];
  @StorageLink('hdyFlagStyle') private flagStyle: string = 'bubble';
  info: (index: number) => void = (_index: number): void => {};
  action: (op: string, index: number) => void = (_op: string, _index: number): void => {};
  private items: HdyNodesSource = new HdyNodesSource();
  private scroller: Scroller = new Scroller();
  private query: string = '';
  @State private order: number = 2;
  @State private hideFailed: boolean = false;
  private indices: number[] = [];
  private readonly material: uiMaterial.Material | undefined = nodeMaterial();
  @State private empty: boolean = false;
  @State private filtering: boolean = false;
  @State private editing: boolean = false;
  @State private expanded: boolean = false;
  @State private pinning: boolean = false;

  aboutToAppear(): void {
    this.refresh();
    this.controller.back = (): boolean => {
      if (!this.editing) {
        return false;
      }
      this.edit(false);
      return true;
    };
  }

  aboutToDisappear(): void {
    this.controller.back = (): boolean => false;
  }

  private edit(show: boolean): void {
    this.getUIContext().getFocusController().clearFocus();
    this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseOut }, (): void => {
      this.editing = show;
    });
    if (!show) {
      this.filter('');
    }
  }

  private count(): number {
    return this.profile.nodes.length - (this.view.excluded?.length ?? 0) - (this.view.sleeping?.length ?? 0);
  }

  private resting(i: number): boolean {
    return !!this.view.sleeping?.includes(i);
  }

  private pinned(i: number): boolean {
    return !!this.profile.keepTop?.pinned.includes(this.profile.nodes[i]);
  }

  private pin(i: number): void {
    const snapshot = this.profile;
    const remove = this.pinned(i);
    const value = keepSettings(snapshot.keepTop, snapshot.keepHeader);
    value.pinned = toggleKeep(value.pinned, snapshot.nodes[i]);
    this.getUIContext().showAlertDialog({
      title: remove ? '取消固定此节点？' : '固定此节点？',
      message: (remove ? '下次测速后此节点可能休眠。' : '此节点将保持运行，不占用最快节点名额。') +
        (this.online ? '保存后会重新连接。' : ''),
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: remove ? '取消固定' : '固定', action: async (): Promise<void> => {
        this.pinning = true;
        try {
          await this.onKeep(snapshot, value);
        } finally {
          this.pinning = false;
        }
      } }
    });
  }

  private chosen(): number {
    return this.profile.selected === AUTO_NODE ? -1 : this.profile.nodes.indexOf(this.profile.selected);
  }

  private current(): number {
    return this.view.active >= 0 ? this.view.active : this.chosen();
  }

  private refresh(): void {
    // Don't move the target under a finger as individual measurements come in.
    if (!this.view.testing || !this.indices.length) {
      this.filter(this.query);
    }
  }

  private filter(query: string): void {
    this.query = query.trim().toLowerCase();
    const nodes = this.profile.nodes;
    const values = this.view.values;
    const hide = this.hideFailed;
    const protocols = this.protocols;
    const selected = this.chosen();
    const order = this.order;
    const result: number[] = [];
    const sleeping = new Set<number>(this.view.sleeping ?? []);
    const excluded = new Set<number>(this.view.excluded ?? []);
    const collapse = !this.query && !this.expanded;
    for (let i = 0; i < nodes.length; ++i) {
      if (excluded.has(i) || (collapse && sleeping.has(i) && i !== selected)) {
        continue;
      }
      if (hide && values.delays[i] === -1 && i !== selected) {
        continue;
      }
      if (!this.query || nodes[i].toLowerCase().includes(this.query) ||
        protocols[i]?.toLowerCase().includes(this.query)) {
        result.push(i);
      }
    }
    if (order === 1) {
      result.sort((a: number, b: number): number => nodes[a].localeCompare(nodes[b]) || a - b);
    } else if (order !== 0) {
      const scores = order === 2 ? values.delays : (order === 3 ? values.downloads : values.uploads);
      result.sort((a: number, b: number): number =>
        rank(scores[a], order === 2) - rank(scores[b], order === 2) || a - b);
    }
    this.indices = sleeping.size ? result.filter((i: number) => !sleeping.has(i))
      .concat(result.filter((i: number) => sleeping.has(i))) : result;
    this.items.replace(this.indices);
    this.empty = result.length === 0;
    this.filtering = this.query.length > 0;
  }

  private locate(): void {
    const row = this.indices.indexOf(this.chosen());
    if (row === -1 && this.filtering) {
      return;
    }
    this.scroller.scrollToIndex(row + (this.filtering ? 0 : 1), true, ScrollAlign.CENTER);
  }

  private speed(index: number): void {
    const count = index === -1 ? this.profile.nodes.length : 1;
    this.getUIContext().showAlertDialog({
      title: count > 1 ? '测试 ' + count + ' 个节点的带宽？' : '测试节点带宽？',
      message: '每个节点从 Cloudflare 下载 256 KiB，上传 128 KiB。预计使用 ' +
        (count === 1 ? '384 KiB' : (count * 0.375).toFixed(2) + ' MiB') + '，另有协议开销。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '开始测速', action: (): void => this.action('speed', index) }
    });
  }

  private autoMember(): number {
    if (this.view.distributed) {
      return -1;
    }
    if (this.chosen() === -1 && this.view.active >= 0) {
      return this.view.active;
    }
    // A cached ping winner says nothing about a pool, jitter or transfer speed.
    return this.lowest ? bestNode(eligibleDelays(this.view.values.delays, this.view.sleeping, this.view.excluded)) : -1;
  }

  private subtitle(index: number): string {
    if (index === -1) {
      if (this.view.distributed) {
        const recent = this.profile.nodes[this.view.recent ?? -1];
        return recent ? '最近分配 · ' + nodeLabel(recent) : '';
      }
      const member = this.profile.nodes[this.autoMember()];
      return member ? this.autoLabel + ' · ' + nodeLabel(member) : this.autoLabel;
    }
    const protocol = (this.protocols[index] || '').toUpperCase();
    const badge = this.resting(index) ? '休眠' : (this.pinned(index) ? '已固定' : '');
    return badge ? (protocol ? protocol + ' · ' + badge : badge) : protocol;
  }

  private delay(index: number): number {
    return this.view.values.delays[index === -1 ? this.autoMember() : index] || 0;
  }

  @Builder
  sortMenu() {
    Menu() {
      ForEach(ORDERS, (label: string, order: number) => {
        MenuItem({ content: label })
          .selected(this.order === order)
          .selectIcon(true)
          .onClick((): void => {
            this.order = order;
            this.filter(this.query);
            this.scroller.scrollEdge(Edge.Top);
          })
      }, (label: string): string => label)
      MenuItem({ content: '隐藏不可用节点' })
        .selected(this.hideFailed)
        .selectIcon(true)
        .onClick((): void => {
          this.hideFailed = !this.hideFailed;
          this.filter(this.query);
        })
      MenuItem({ content: '国旗显示', builder: this.flagMenu })
    }
  }

  @Builder
  flagMenu() {
    Menu() {
      ForEach(['bubble', 'both', 'server', 'exit'], (key: string, index: number) => {
        MenuItem({ content: ['双旗 · 气泡', '双旗 · 对角', '服务器地区', '出口地区'][index] })
          .selected(this.flagStyle === key).selectIcon(true)
          .onClick((): void => { this.flagStyle = key; })
      }, (key: string): string => key)
    }
  }

  @Builder
  speedMenu() {
    Menu() {
      if (this.current() !== -1) {
        MenuItem({ content: '当前节点' })
          .id('hdy-speed-current')
          .onClick((): void => this.speed(this.current()))
      }
      MenuItem({ content: '全部节点' })
        .onClick((): void => this.speed(-1))
    }
  }

  @Builder
  ping(index: number) {
    Button({ type: ButtonType.Capsule }) {
      if (this.delay(index) === -2 || this.switching === index) {
        LoadingProgress().color($r('app.color.ui_accent')).width(20).height(20)
      } else if (this.delay(index) === 0) {
        SymbolGlyph($r('sys.symbol.bolt'))
          .fontSize('18vp')
          .fontColor([$r('app.color.ui_secondary')])
      } else {
        Text(this.delay(index) > 0 ? this.delay(index) + ' ms' : '超时')
          .fontColor(this.delay(index) > 0 ? $r('app.color.ui_accent') : $r('app.color.ui_error'))
          .fontSize(13).maxLines(1).maxFontScale(1.35)
          .fontWeight(FontWeight.Medium)
      }
    }
    .id('hdy-ping-' + index)
    .padding({ left: 8, right: 8 })
    .constraintSize({ minWidth: 48, minHeight: 44 })
    .backgroundColor(Color.Transparent)
    .accessibilityText('测延迟')
    .enabled(!this.view.testing && this.switching === -2)
    .onClick((): void => this.action('test', index))
  }

  @Builder
  node(index: number) {
    Row({ space: 6 }) {
      Row({ space: 12 }) {
        Stack() {
          HdyNodeIcon({
            label: index === -1 ? '' : this.profile.nodes[index],
            server: flagFor(this.flags, index).server, exit: flagFor(this.flags, index).exit,
            automatic: index === -1, selected: this.chosen() === index
          })
        }
        .width(44).height(48).id('hdy-info-' + index).accessibilityText('查看节点详情')
        .onClick((): void => this.info(index))
        Column({ space: 4 }) {
          Text(index === -1 ? (this.view.distributed ? '自动选择 · ' + this.autoLabel : '自动选择') :
            nodeLabel(this.profile.nodes[index]))
            .fontSize(16)
            .fontWeight(this.chosen() === index ? FontWeight.Medium : FontWeight.Regular)
            .maxLines(2)
            .fontColor($r('app.color.ui_text'))
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.subtitle(index)) {
            Text(this.subtitle(index))
              .fontSize(12)
              .fontColor($r('app.color.ui_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          if (this.view.values.downloads[index] || this.view.values.uploads[index]) {
            Text('↓ ' + rate(this.view.values.downloads[index]) + '   ↑ ' + rate(this.view.values.uploads[index]))
              .fontSize(12)
              .fontColor($r('app.color.ui_secondary'))
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .constraintSize({ minHeight: 70 })
      .padding({ top: 10, bottom: 10, left: 7 })
      .layoutWeight(1)
      .id('hdy-row-' + index + (this.chosen() === index ? '-selected' : ''))
      .accessibilityGroup(true)
      .accessibilitySelected(this.chosen() === index)
      .enabled(this.switching === -2)
      .onClick((): void => this.action('select', index))
      .gesture(LongPressGesture().onAction((): void => {
        if (this.switching === -2) {
          this.info(index);
        }
      }))
      if (this.resting(index) && this.delay(index) !== -2) {
        Button('唤醒').height(44).padding({ left: 10, right: 10 }).fontSize(14)
          .fontColor($r('app.color.ui_accent')).backgroundColor(Color.Transparent)
          .id('hdy-wake-' + index).enabled(this.online && !this.view.testing && this.switching === -2)
          .onClick((): void => this.action('wake', index))
      } else {
        this.ping(index)
      }
      if (index >= 0 && this.offersKeep() && !this.profile.keepTop?.tags.length) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.pin_fill')).fontSize('17vp')
            .fontColor([this.pinned(index) ? $r('app.color.ui_accent') : $r('app.color.ui_secondary')])
            .rotate({ angle: this.pinned(index) ? 0 : 35 }).animation({ duration: 200, curve: Curve.EaseOut })
        }.height(44).width(44).backgroundColor(Color.Transparent).id('hdy-keep-options-' + index)
        .enabled(!this.pinning && this.switching === -2)
        .accessibilityText(this.pinned(index) ? '取消固定节点' : '固定节点')
        .onClick((): void => this.pin(index))
      }
    }
    .width('100%')
    .padding({ right: 6 })
    .backgroundColor(this.chosen() === index ? $r('app.color.ui_selected') : $r('app.color.ui_surface'))
    .borderRadius(16)
    .animation({ duration: 180, curve: Curve.EaseOut })
  }

  @Builder
  tools() {
    Column({ space: 12 }) {
      if (!this.view.testing) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.gauge_with_dots_needle_33percent'))
            .fontSize('22vp')
            .fontColor([$r('app.color.ui_accent')])
        }
        .id('hdy-speed')
        .accessibilityText('测带宽')
        .width(48)
        .height(48)
        .backgroundColor(this.material ? Color.Transparent : $r('app.color.ui_container'))
        .systemMaterial(this.material)
        .bindMenu(this.speedMenu)
        .transition(TransitionEffect.scale({ x: 0.75, y: 0.75 }).combine(TransitionEffect.OPACITY))
      }
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph(this.view.testing ? $r('sys.symbol.stop_circle') : $r('sys.symbol.bolt_fill'))
          .fontSize('25vp')
          .fontColor([$r('app.color.ui_control')])
      }
      .width(56)
      .height(56)
      .id(this.view.testing ? 'hdy-cancel' : 'hdy-test')
      .accessibilityText(this.view.testing ? '停止测速' : '测试全部节点延迟')
      .backgroundColor($r('app.color.ui_accent'))
      .shadow(USE_FLAT_PANELS ? { radius: 0 } : ShadowStyle.OUTER_DEFAULT_SM)
      .onClick((): void => this.action(this.view.testing ? 'cancel' : 'test', -1))
    }
    .enabled(this.switching === -2)
    .margin({ right: 8, bottom: 12 })
    .animation({ duration: 210, curve: Curve.EaseOut })
  }

  private offersKeep(): boolean {
    return this.profile.nodes.length > 5 || !!this.profile.keepTop || this.profile.keepHeader !== undefined;
  }

  @Builder
  keepStatus() {
    Column({ space: 5 }) {
      Row({ space: 6 }) {
        Button({ type: ButtonType.Capsule }) {
          Text(keepLabel(keepSettings(this.profile.keepTop, this.profile.keepHeader)))
            .fontColor($r('app.color.ui_accent')).fontSize(14).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }.height(42).padding({ left: 10, right: 10 }).constraintSize({ maxWidth: '50%' })
        .id('hdy-keep-summary').backgroundColor($r('app.color.ui_container')).onClick((): void => this.edit(true))
        Blank()
        Text((this.online ? '运行 ' + this.count() + ' / ' : '共 ') + this.profile.nodes.length + ' 个')
          .fontSize(14).fontColor($r('app.color.ui_secondary')).maxLines(1).id('hdy-keep-live')
      }.width('100%')
      Progress({ value: this.online ? this.count() : this.profile.nodes.length,
        total: this.profile.nodes.length, type: ProgressType.Linear })
        .width('100%').color($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_divider'))
      if (this.online && this.view.sleeping?.length && !this.filtering) {
        Row({ space: 6 }) {
          Button((this.expanded ? '隐藏' : '显示') + '休眠节点 · ' + (this.view.sleeping?.length ?? 0))
            .height(44).fontSize(14).padding({ left: 8, right: 8 })
            .fontColor($r('app.color.ui_accent')).backgroundColor(Color.Transparent).id('hdy-rest-toggle')
            .onClick((): void => {
              this.expanded = !this.expanded;
              this.filter(this.query);
            })
          Blank()
          Button('全部唤醒').height(44).fontSize(14).padding({ left: 8, right: 8 })
            .fontColor($r('app.color.ui_accent')).backgroundColor(Color.Transparent).id('hdy-wake-all')
            .enabled(!this.view.testing && this.switching === -2)
            .onClick((): void => this.action('wake', -1))
        }.width('100%').transition(TransitionEffect.OPACITY)
      }
    }.width('100%').padding({ left: 6, right: 6 })
  }

  @Builder
  listing() {
    Column({ space: 12 }) {
      Row({ space: 4 }) {
        Search({ placeholder: '搜索节点' })
          .onChange((query: string): void => this.filter(query))
          .backgroundColor($r('app.color.ui_surface'))
          .layoutWeight(1)
          .height(46)
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.scope')).fontSize('21vp').fontColor([$r('app.color.ui_secondary')])
        }
        .width(44).height(44)
        .id('hdy-locate')
        .accessibilityText('定位当前节点')
        .backgroundColor(Color.Transparent)
        .onClick((): void => this.locate())
        if (this.profile.nodes.length > 0) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.slider_horizontal_2')).fontSize('21vp')
              .fontColor([this.offersKeep() ? $r('app.color.ui_accent') : $r('app.color.ui_secondary')])
          }.width(44).height(44).backgroundColor(Color.Transparent).id('hdy-keep-open')
          .accessibilityText('保留节点和筛选').onClick((): void => this.edit(true))
        }
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.sort')).fontSize('21vp').fontColor([$r('app.color.ui_secondary')])
        }
        .width(44).height(44)
        .id('hdy-sort')
        .accessibilityText('排序和筛选')
        .backgroundColor(Color.Transparent)
        .bindMenu(this.sortMenu)
      }
      .width('100%')
      if (this.offersKeep()) {
        this.keepStatus()
      }
      Stack({ alignContent: Alignment.BottomEnd }) {
        List({ space: 6, scroller: this.scroller }) {
          if (!this.filtering) {
            ListItem() {
              this.node(-1)
            }
          }
          if (this.empty) {
            ListItem() {
              Text('没有匹配的节点')
                .fontColor($r('app.color.ui_secondary'))
                .textAlign(TextAlign.Center)
                .width('100%')
                .margin({ top: 24 })
            }
          }
          LazyForEach(this.items, (index: number) => {
            ListItem() {
              this.node(index)
            }
          }, (index: number): string => 'node-' + index)
        }
        .scrollBar(BarState.Off)
        .width('100%')
        .height('100%')
        .contentEndOffset(142)
        .cachedCount(4)
        this.tools()
      }
      .layoutWeight(1)
      .width('100%')
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Column() {
      if (this.editing) {
        HdyKeepTop({ profile: this.profile, delays: this.view.values.delays,
          onBack: (): void => this.edit(false), onKeep: this.onKeep })
      } else {
        this.listing()
      }
    }.width('100%').height('100%')
  }
}
