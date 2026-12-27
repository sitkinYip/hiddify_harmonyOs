import { uiMaterial } from '@kit.ArkUI';
import { AUTO_NODE, VpnProfile } from '../profiles/ProfileStore';
import { HdyNodeIcon } from './HdyNodeIcon';
import { nodeLabel } from './NodeRegion';
import { nodeMaterial } from './Material';

export interface HopView {
  code: number;
  selected: number;
  active: number;
  testing: boolean;
  delays: number[];
  invalid?: number[];
  excluded?: number[];
  sleeping?: number[];
}

export function emptyHop(): HopView {
  return { code: 0, selected: -1, active: -1, testing: false, delays: [] };
}

@Component
export struct HdyChainNodes {
  @Prop profile: VpnProfile;
  @Prop selected: string;
  @Prop view: HopView;
  @Prop online: boolean;
  @Prop busy: boolean;
  onAction: (op: string, index: number) => void = (): void => {};
  @State private query: string = '';
  @State private limit: number = 64;
  private readonly surface: uiMaterial.Material | undefined = nodeMaterial();

  private matches(): number[] {
    const rows: number[] = [];
    const term = this.query.trim().toLowerCase();
    for (let i = 0; i < this.profile.nodes.length && rows.length < this.limit; ++i) {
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

  private latency(index: number): string {
    if (!this.online) {
      return '';
    }
    if (this.unavailable(index)) {
      return '不可用';
    }
    if (this.view.sleeping?.includes(index)) {
      return '休眠';
    }
    const value = this.view.delays[index < 0 ? this.view.active : index] ?? 0;
    return value > 0 ? value + ' ms' : value === -1 ? '超时' : value === -2 ? '检测中' : '—';
  }

  private autoTitle(): string {
    return this.online && this.selected === AUTO_NODE && this.profile.nodes[this.view.active] ?
      nodeLabel(this.profile.nodes[this.view.active]) : '最低延迟';
  }

  @Builder
  row(index: number) {
    Row({ space: 10 }) {
      HdyNodeIcon({ label: index < 0 ? AUTO_NODE : this.profile.nodes[index], automatic: index < 0, diameter: 28 })
      Column({ space: 3 }) {
        Text(index < 0 ? '自动选择' : nodeLabel(this.profile.nodes[index]))
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).fontSize(16)
          .fontColor(this.chosen(index) ? $r('app.color.ui_accent') : $r('app.color.ui_text'))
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
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Search({ value: this.query, placeholder: '搜索节点' })
          .id('hdy-hop-search').height(46).layoutWeight(1)
          .onChange((value: string): void => { this.query = value; this.limit = 64; })
        if (this.online) {
          Button(this.view.testing ? '停止' : '测延迟')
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
        Text('节点组不可用，请重新连接').fontSize(14).fontColor($r('app.color.ui_error'))
      } else if (this.selected !== AUTO_NODE && !this.profile.nodes.includes(this.selected)) {
        Text('原节点已移除，请重新选择').fontSize(14).fontColor($r('app.color.ui_error'))
      }
      if (this.query && !this.matches().length) {
        Text('未找到节点').fontSize(15).fontColor($r('app.color.ui_secondary'))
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
