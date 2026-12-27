import { deviceInfo } from '@kit.BasicServicesKit';
import { VpnState } from '../vpn/VpnController';
import { tapFeedback } from './TapFeedback';

const HOLD_MS = 1500;
const RING_DELAY_MS = 110;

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
  @Prop motion: boolean = true;
  @Prop status: VpnState;
  @Prop ready: boolean;
  @Prop upLight: number;
  @Prop downLight: number;
  @Prop actionName: string;
  @Prop hold: boolean = false;
  @Prop protectedMode: boolean = false;
  onToggle: () => void = (): void => {};
  onHoldHint: () => void = (): void => {};
  @State private pressed: boolean = false;
  @State private progress: number = 0;
  private completed: boolean = false;
  private holdCancelled: boolean = false;
  private holdX: number = 0;
  private holdY: number = 0;

  // Only the protected disconnect needs feedback before a gesture completes.
  // Delay the ring without extending the 1.5 s confirmation gesture.
  private trackHold(event: TouchEvent): void {
    if (event.type === TouchType.Down) {
      this.completed = false;
      this.holdCancelled = event.touches.length !== 1;
      if (!this.hold || this.holdCancelled) {
        return;
      }
      this.holdX = event.touches[0].windowX;
      this.holdY = event.touches[0].windowY;
      this.getUIContext().animateTo({
        delay: RING_DELAY_MS, duration: HOLD_MS - RING_DELAY_MS, curve: Curve.Linear
      }, (): void => { this.progress = 100; });
      return;
    }
    if (this.progress === 0) {
      return;
    }
    if (event.type === TouchType.Move && event.touches.length === 1 &&
      Math.hypot(event.touches[0].windowX - this.holdX, event.touches[0].windowY - this.holdY) < 8) {
      return;
    }
    this.holdCancelled = event.type !== TouchType.Up;
    this.getUIContext().animateTo({ duration: 120, curve: Curve.EaseOut }, (): void => { this.progress = 0; });
  }

  private ink(): ResourceColor {
    switch (this.status) {
      case VpnState.Connected:
        return $r('app.color.power_connected');
      case VpnState.Starting:
      case VpnState.Reloading:
      case VpnState.Stopping:
        return $r('app.color.power_starting');
      case VpnState.Failed:
      case VpnState.Unconfirmed:
      case VpnState.Blocked:
        return $r('app.color.power_error');
      default:
        return $r('app.color.power_idle');
    }
  }

  build() {
    Stack() {
      if (this.motion && this.status === VpnState.Connected) {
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
      if (this.motion && (this.status === VpnState.Starting || this.status === VpnState.Stopping || this.status === VpnState.Reloading)) {
        HdySweep({ stopping: this.status === VpnState.Stopping })
      }
      Button({ type: ButtonType.Circle, stateEffect: false }) {
        Image($r('app.media.hdy_logo'))
          .width(74)
          .height(74)
          .fillColor(this.ink())
          .translate({ y: -1.5 })
          .opacity(this.ready ? 1 : 0.38)
          .animation({ duration: this.motion ? 430 : 0, curve: Curve.EaseInOut })
          .accessibilityLevel('no')
      }
      .width(148)
      .height(148)
      // Keep the resting mark transparent. Only mask the animated sweep
      // and traffic lights underneath the button while the VPN is active.
      .backgroundColor(this.status === VpnState.Idle || this.status === VpnState.Failed ?
        Color.Transparent : $r('app.color.ui_background'))
      .radialGradient({
        center: ['48%', '47%'], radius: 80,
        colors: [[$r('app.color.power_center'), 0.74], [$r('app.color.power_face'), 0.84],
          [$r('app.color.power_edge'), 1]]
      })
      .shadow({ radius: FLAT_BUTTON ? 0 : 19, color: $r('app.color.power_shadow'), offsetY: 5 })
      .accessibilityText(this.actionName)
      .onTouch((event: TouchEvent): void => this.trackHold(event))
      .id('hdy-power')
      .onClick((): void => {
        if (this.completed) {
          this.completed = false;
          return;
        }
        if (this.motion) {
          tapFeedback(this.getUIContext(), (active: boolean): void => { this.pressed = active; });
        }
        if (this.hold) {
          this.onHoldHint();
        } else {
          this.onToggle();
        }
      })
      .parallelGesture(LongPressGesture({ repeat: false, duration: HOLD_MS }).onAction((): void => {
        if (this.hold && !this.holdCancelled) {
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
          .backgroundColor($r('app.color.ui_surface')).borderRadius(18)
          .translate({ x: 48, y: 48 })
          .hitTestBehavior(HitTestMode.None)
          .id('hdy-power-guard')
      }
      if (this.status === VpnState.Failed) {
        SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
          .fontColor([$r('app.color.power_error')])
          .fontSize('32vp')
          .backgroundColor($r('app.color.ui_surface'))
          .borderRadius(18)
          .translate({ x: 41, y: 41 })
          .hitTestBehavior(HitTestMode.None)
      }
    }
    .width(148)
    .height(148)
    .scale({ x: this.pressed ? 0.94 : 1, y: this.pressed ? 0.94 : 1 })
  }
}
