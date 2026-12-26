import { deviceInfo } from '@kit.BasicServicesKit';
import { VpnState } from '../vpn/VpnController';

const FLAT_BUTTON = deviceInfo.abiList.includes('x86_64');

// Match the 148 vp face and the half-width mark in Hiddify's Eclipse button.
// Animate transforms on the compositor, outside the map's layer.
@Component
struct HdySweep {
  @Prop stopping: boolean;
  @State private angle: number = 0;

  build() {
    Stack()
      .width(148)
      .height(148)
      .borderRadius(74)
      .sweepGradient({
        center: ['50%', '50%'],
        colors: [['#00455FE9', 0], ['#38455FE9', 0.54], ['#FF455FE9', 0.97], ['#00455FE9', 1]]
      })
      .scale({ x: 1.066, y: 1.066 })
      .rotate({ angle: this.angle })
      .animation({ duration: 1450, curve: Curve.Linear, iterations: -1 })
      .onAppear((): void => {
        this.angle = this.stopping ? -360 : 360;
      })
      .hitTestBehavior(HitTestMode.None)
  }
}

@Component
struct HdyRipple {
  @State private expanded: boolean = false;

  build() {
    Stack()
      .width(148)
      .height(148)
      .border({ radius: 74, color: '#44A334', width: 2 })
      .opacity(this.expanded ? 0 : 0.55)
      .scale({ x: this.expanded ? 1.45 : 1, y: this.expanded ? 1.45 : 1 })
      .animation({ duration: 1350, curve: Curve.EaseOut })
      .onAppear((): void => {
        this.expanded = true;
      })
      .hitTestBehavior(HitTestMode.None)
  }
}

@Component
export struct HdyConnectionButton {
  @Prop status: VpnState;
  @Prop ready: boolean;
  @Prop upLight: number;
  @Prop downLight: number;
  @Prop actionName: string;
  @Prop hold: boolean = false;
  @Prop protectedMode: boolean = false;
  onToggle: () => void = (): void => {};
  @State private pressed: boolean = false;
  @State private progress: number = 0;
  private completed: boolean = false;

  private touch(event: TouchEvent): void {
    if (event.type === TouchType.Move) {
      return;
    }
    this.pressed = event.type === TouchType.Down;
    if (this.pressed) {
      this.completed = false;
    }
    const fill = this.pressed && this.hold;
    this.getUIContext().animateTo({ duration: fill ? 1500 : 240, curve: Curve.Linear }, (): void => {
      this.progress = fill ? 100 : 0;
    });
  }

  private ink(): string {
    switch (this.status) {
      case VpnState.Connected:
        return '#44A334';
      case VpnState.Starting:
      case VpnState.Reloading:
      case VpnState.Stopping:
        return '#455FE9';
      case VpnState.Failed:
      case VpnState.Unconfirmed:
      case VpnState.Blocked:
        return '#D43337';
      default:
        return '#4A4D8B';
    }
  }

  build() {
    Stack() {
      if (this.status === VpnState.Connected) {
        Stack()
          .width(148)
          .height(148)
          .radialGradient({
            center: ['50%', '50%'], radius: 74,
            colors: [['#FDAC12', 0.67], ['#7FFCAB12', 0.75], ['#00FCAB12', 1]]
          })
          .scale({ x: 1.48, y: 1.48 })
          .opacity(this.downLight)
          .animation({ duration: 750, curve: Curve.EaseInOut })
          .hitTestBehavior(HitTestMode.None)
        Stack()
          .width(148)
          .height(148)
          .radialGradient({
            center: ['50%', '50%'], radius: 74,
            colors: [['#002563EB', 0.47], ['#A0397CFF', 0.58], ['#002563EB', 1]]
          })
          .scale({ x: 1.96, y: 1.96 })
          .opacity(this.upLight)
          .animation({ duration: 750, curve: Curve.EaseInOut })
          .hitTestBehavior(HitTestMode.None)
        HdyRipple()
      }
      if (this.status === VpnState.Starting || this.status === VpnState.Stopping || this.status === VpnState.Reloading) {
        HdySweep({ stopping: this.status === VpnState.Stopping })
      }
      Button({ type: ButtonType.Circle }) {
        Image($r('app.media.hdy_logo'))
          .width(74)
          .height(74)
          .fillColor(this.ink())
          .translate({ y: -1.5 })
          .opacity(this.ready ? 1 : 0.38)
          .animation({ duration: 430, curve: Curve.EaseInOut })
          .accessibilityLevel('no')
      }
      .width(148)
      .height(148)
      .backgroundColor(Color.White)
      .radialGradient({
        center: ['48%', '47%'], radius: 80,
        colors: [['#FFFFFF', 0.74], ['#FEFEFF', 0.84], ['#E8E8EB', 1]]
      })
      .shadow({ radius: FLAT_BUTTON ? 0 : 19, color: FLAT_BUTTON ? '#00000000' : '#33080A22', offsetY: 5 })
      .accessibilityText(this.actionName)
      .onTouch((event: TouchEvent): void => this.touch(event))
      .id('hdy-power')
      .onClick((): void => {
        if (this.completed) {
          this.completed = false;
        } else if (this.hold) {
          this.getUIContext().getPromptAction().showToast({ message: '长按 1.5 秒断开 VPN 并解除保护' });
        } else {
          this.onToggle();
        }
      })
      .parallelGesture(LongPressGesture({ repeat: false, duration: 1500 }).onAction((): void => {
        if (this.hold) {
          this.completed = true;
          this.onToggle();
        }
      }))
      if (this.hold) {
        Progress({ value: this.progress, total: 100, type: ProgressType.Ring })
          .width(158).height(158)
          .color('#E75269')
          .backgroundColor(Color.Transparent)
          .style({ strokeWidth: 4, enableSmoothEffect: false })
          .hitTestBehavior(HitTestMode.None)
          .accessibilityLevel('no')
      }
      if (this.protectedMode && this.status !== VpnState.Failed) {
        SymbolGlyph($r('sys.symbol.lock_shield'))
          .fontColor(['#D83B58']).fontSize('23vp').padding(5)
          .backgroundColor(Color.White).borderRadius(18)
          .translate({ x: 48, y: 48 })
          .hitTestBehavior(HitTestMode.None)
          .id('hdy-power-guard')
      }
      if (this.status === VpnState.Failed) {
        SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
          .fontColor(['#D43337'])
          .fontSize('32vp')
          .backgroundColor(Color.White)
          .borderRadius(18)
          .translate({ x: 41, y: 41 })
          .hitTestBehavior(HitTestMode.None)
      }
    }
    .width(148)
    .height(148)
    .scale({ x: this.pressed ? 0.94 : 1, y: this.pressed ? 0.94 : 1 })
    .animation({ duration: 170, curve: Curve.EaseOut })
  }
}
