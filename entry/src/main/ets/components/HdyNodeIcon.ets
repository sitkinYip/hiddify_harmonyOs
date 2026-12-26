import { PathShape } from '@kit.ArkUI';
import { flagCountries } from './NodeRegion';

@Component
export struct HdyNodeIcon {
  @Prop @Watch('resolve') label: string;
  @Prop @Watch('resolve') server: string = '';
  @Prop @Watch('resolve') exit: string = '';
  @StorageLink('hdyFlagStyle') @Watch('resolve') private style: string = 'bubble';
  @Prop automatic: boolean = false;
  @Prop selected: boolean = false;
  @Prop diameter: number = 30;
  @State private region: string = '';
  @State private topRegion: string = '';
  @State private split: boolean = false;
  @State private loaded: boolean = false;

  aboutToAppear(): void {
    this.resolve();
  }

  private resolve(): void {
    const next = flagCountries(this.label, this.server, this.exit, this.style);
    this.topRegion = next.server;
    this.split = next.split;
    if (this.region !== next.main) {
      this.loaded = false;
      this.region = next.main;
    }
  }

  private topTriangle(): PathShape {
    // PathShape commands are in physical pixels, unlike the vp image size.
    const side = this.getUIContext().vp2px(this.diameter);
    return new PathShape({ commands: 'M0 0 L' + side + ' 0 L0 ' + side + ' Z' });
  }

  @Builder
  flags() {
    Stack() {
      Image($rawfile('node-flags/' + this.region + '.svg'))
        .width(this.diameter)
        .height(this.diameter)
        .objectFit(ImageFit.Cover)
        .id(this.loaded ? 'hdy-node-flag' : 'hdy-node-flag-loading')
        .onComplete((): void => { this.loaded = true; })
        .onError((): void => { this.region = ''; })
      if (this.topRegion && this.split) {
        Image($rawfile('node-flags/' + this.topRegion + '.svg'))
          .width(this.diameter).height(this.diameter)
          .objectFit(ImageFit.Cover)
          .clipShape(this.topTriangle())
          .id('hdy-node-flag-split')
          .onError((): void => { this.topRegion = ''; })
        Row()
          .width(this.diameter).height(1)
          .backgroundColor($r('app.color.ui_surface'))
          .rotate({ angle: -45 })
      }
    }
    .width(this.diameter).height(this.diameter)
    .borderRadius(this.diameter / 2).clip(true)
  }

  @Builder
  bubble() {
    Stack() {
      Image($rawfile('node-flags/' + this.topRegion + '.svg'))
        .width(this.diameter * 0.48).height(this.diameter * 0.48)
        .objectFit(ImageFit.Cover)
        .borderRadius(this.diameter * 0.24).clip(true)
        .id('hdy-node-flag-bubble')
        .onError((): void => { this.topRegion = ''; })
    }
    .width(this.diameter * 0.48 + 5).height(this.diameter * 0.48 + 5)
    .linearGradient({ angle: 135, colors: [[$r('app.color.ui_accent'), 0], [$r('app.color.ui_text'), 1]] })
    .border({ width: 1, color: $r('app.color.ui_surface') })
    .borderRadius({ topLeft: this.diameter / 2, topRight: this.diameter / 2,
      bottomLeft: this.diameter / 2, bottomRight: 2 })
    .shadow({ radius: 3, color: '#2B000000', offsetY: 1 })
    .translate({ x: -3, y: -3 })
    .transition(TransitionEffect.scale({ x: 0.75, y: 0.75 }).combine(TransitionEffect.OPACITY))
  }

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      if (this.automatic) {
        Image($r('app.media.hdy_node_auto'))
          .width(this.diameter)
          .height(this.diameter)
          .id('hdy-node-auto')
      } else if (this.region) {
        Stack({ alignContent: Alignment.TopStart }) {
          this.flags()
          if (this.topRegion && !this.split) {
            this.bubble()
          }
        }
        .width(this.diameter).height(this.diameter)
      } else {
        Stack() {
          SymbolGlyph($r('sys.symbol.paperplane'))
            .fontSize(this.diameter * 0.62 + 'vp')
            .fontColor([$r('app.color.ui_accent')])
        }
        .width(this.diameter)
        .height(this.diameter)
        .backgroundColor($r('app.color.ui_container'))
        .borderRadius(this.diameter / 2)
        .id('hdy-node-generic')
      }
      if (this.selected) {
        Stack() {
          Circle().width(15).height(15).fill($r('app.color.ui_surface'))
          SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
            .fontSize('14vp')
            .fontColor([$r('app.color.ui_accent')])
        }
        .translate({ x: 4, y: 3 })
        .transition(TransitionEffect.scale({ x: 0.75, y: 0.75 }).combine(TransitionEffect.OPACITY))
      }
    }
    .width(this.diameter)
    .height(this.diameter)
    .accessibilityLevel('no')
    .hitTestBehavior(HitTestMode.None)
  }
}
