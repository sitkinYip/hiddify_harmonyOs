import { uiMaterial } from '@kit.ArkUI';
import { HdyNodeIcon } from './HdyNodeIcon';
import { nodeMaterial } from './Material';
import { displaySize } from './HdyProfileCard';
import { FlagInfo } from '../profiles/NodeDiagnostics';
import { localizedMode, useEnglish } from '../settings/Experience';

@Component
export struct HdyHomeNode {
  @StorageProp('hdyLanguage') private language: string = 'system';
  @Prop name: string;
  @Prop iconLabel: string;
  @Prop flags: FlagInfo;
  @Prop exitIP: string;
  @Prop protocol: string;
  @Prop mode: string;
  @Prop secondary: string;
  @Prop recent: string;
  @Prop description: string;
  @Prop infoLabel: string;
  @Prop speedLabel: string;
  @Prop online: boolean;
  @Prop canTest: boolean;
  @Prop up: number;
  @Prop down: number;
  @BuilderParam goal: () => void;
  onInfo: () => void = (): void => {};
  onList: () => void = (): void => {};
  onTest: () => void = (): void => {};
  onLatency: () => void = (): void => {};
  onChain: () => void = (): void => {};
  private readonly surface: uiMaterial.Material | undefined = nodeMaterial();

  private trafficLabel(): string {
    const upload = displaySize(this.up);
    const download = displaySize(this.down);
    return useEnglish(this.language) ? 'Uploaded ' + upload + ', downloaded ' + download :
      '已上传 ' + upload + '，已下载 ' + download;
  }

  @Builder
  traffic() {
    Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
      Row({ space: 4 }) {
        SymbolGlyph($r('sys.symbol.arrow_up')).fontSize('13vp').fontColor([$r('app.color.ui_accent')])
        Text(displaySize(this.up)).fontSize(13).fontColor($r('app.color.ui_secondary'))
      }.margin({ right: 4 })
      Row({ space: 4 }) {
        SymbolGlyph($r('sys.symbol.arrow_down')).fontSize('13vp').fontColor([$r('app.color.ui_accent')])
        Text(displaySize(this.down)).fontSize(13).fontColor($r('app.color.ui_secondary'))
      }
    }.id('hdy-node-traffic').accessibilityGroup(true).accessibilityText(this.trafficLabel())
  }

  build() {
    Row({ space: 4 }) {
      Stack() {
        HdyNodeIcon({ label: this.iconLabel, automatic: !this.iconLabel,
          server: this.flags.server, exit: this.flags.exit })
      }
      .width(44).height(44).id('hdy-home-info').accessibilityText(this.infoLabel)
      .onClick((): void => this.onInfo())
      Column({ space: 4 }) {
        Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, justifyContent: FlexAlign.SpaceBetween }) {
          Text(this.name).id('hdy-node-title').fontWeight(FontWeight.Medium).fontSize(16)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).ellipsisMode(EllipsisMode.CENTER)
            .fontColor($r('app.color.ui_text')).padding({ right: 6 })
          if (this.recent) {
            Text(this.recent).id('hdy-node-recent').fontSize(12)
              .fontColor($r('app.color.ui_secondary')).maxLines(1).maxFontScale(1.35)
          }
        }.width('100%')
        if (this.secondary) {
          Text(this.secondary).id('hdy-chain-member').fontSize(13).fontColor($r('app.color.ui_secondary'))
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        if (this.protocol || this.mode || this.online) {
          Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
            if (this.protocol) {
              Text(this.protocol.toUpperCase()).fontSize(12).fontColor($r('app.color.ui_secondary'))
                .margin({ right: 8 }).id('hdy-home-protocol')
            }
            if (this.mode) {
              Text(localizedMode(this.mode, this.language)).id('hdy-node-mode').fontSize(13)
                .fontColor($r('app.color.ui_secondary')).margin({ right: 8 })
            }
            if (this.online && !this.secondary) {
              this.traffic()
            }
          }.width('100%')
        }
        if (this.online && this.exitIP) {
          Text(this.exitIP).fontSize(12).fontColor($r('app.color.ui_secondary')).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis }).id('hdy-home-exit')
            .onClick((): void => this.onInfo())
            .gesture(LongPressGesture().onAction((): void => this.onLatency()))
        }
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      if (this.canTest) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.gauge_with_dots_needle_33percent'))
            .fontSize('20vp').fontColor([$r('app.color.ui_accent')])
        }.width(44).height(44).backgroundColor(Color.Transparent)
          .id('hdy-home-speed').accessibilityText(this.speedLabel)
          .onClick((): void => this.onTest())
          .gesture(LongPressGesture().onAction((): void => this.onLatency()))
      }
      this.goal()
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize('16vp').fontColor([$r('app.color.ui_secondary')])
    }
    .width('100%').constraintSize({ minHeight: 77 }).padding({ top: 12, bottom: 12, left: 9, right: 12 })
    .backgroundColor(this.surface ? Color.Transparent : $r('app.color.ui_surface'))
    .borderRadius(15).systemMaterial(this.surface).id('hdy-nodes')
    .accessibilityText(this.description)
    .onClick((): void => this.onList())
    .gesture(LongPressGesture().onAction((): void => this.onChain()))
  }
}
