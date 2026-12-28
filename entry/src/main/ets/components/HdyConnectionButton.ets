import { deviceInfo } from '@kit.BasicServicesKit';
import { VpnState } from '../vpn/VpnController';
import { tapFeedback } from './TapFeedback';

const HOLD_MS = 1500;
const RING_DELAY_MS = 110;
const CANCEL_MS = 180;

const FLAT_BUTTON = deviceInfo.abiList.includes('x86_64');

// Drive the arc with the same timing as the face. Progress's built-in smoothing
// has a separate clock and can lag behind the long-press gesture.
@AnimatableExtend(Progress)
function holdArc(value: number) {
  .value(value)
}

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
  @Prop @Watch('holdChanged') hold: boolean = false;
  @Prop protectedMode: boolean = false;
  onToggle: () => void = (): void => {};
  onHoldHint: () => void = (): void => {};
  @State private pressed: boolean = false;
  @State private progress: number = 0;
  @State private fading: boolean = false;
  private tracking: boolean = false;
  private completed: boolean = false;
  private holdCancelled: boolean = false;
  private attempt: number = 0;
  private finger: number = -1;
  private holdX: number = 0;
  private holdY: number = 0;

  // Only the protected disconnect needs feedback before a gesture completes.
  // Delay the ring without extending the 1.5 s confirmation gesture.
  private trackHold(event: TouchEvent): void {
    if (event.type === TouchType.Down) {
      if (event.touches.length !== 1) {
        this.cancelHold(true);
        return;
      }
      this.completed = false;
      this.holdCancelled = false;
      if (!this.hold) {
        return;
      }
      this.attempt++;
      this.tracking = true;
      this.finger = event.touches[0].id;
      this.holdX = event.touches[0].windowX;
      this.holdY = event.touches[0].windowY;
      if (this.fading && this.progress) {
        this.setProgress(0);
      }
      this.fading = false;
      this.setProgress(100);
      return;
    }
    if (!this.tracking) {
      return;
    }
    if (event.type === TouchType.Move && event.touches.length === 1 && event.touches[0].id === this.finger &&
      Math.hypot(event.touches[0].windowX - this.holdX, event.touches[0].windowY - this.holdY) < 8) {
      return;
    }
    this.cancelHold(event.type !== TouchType.Up);
  }

  private holdTiming(value: number): AnimateParam {
    if (value > 0) {
      return { delay: RING_DELAY_MS, duration: HOLD_MS - RING_DELAY_MS, curve: Curve.Linear };
    }
    return { duration: this.fading ? 0 : CANCEL_MS, curve: Curve.EaseOut };
  }

  private setProgress(value: number): void {
    try {
      this.getUIContext().animateTo(this.holdTiming(value), (): void => { this.progress = value; });
    } catch {
      this.progress = value;
    }
  }

  private cancelHold(suppressClick: boolean): void {
    this.holdCancelled = suppressClick;
    if (this.tracking) {
      this.tracking = false;
      this.setProgress(0);
    }
  }

  private holdChanged(): void {
    if (!this.hold && this.tracking) {
      this.cancelHold(true);
    }
  }

  private confirmHold(): void {
    if (!this.hold || !this.tracking || this.holdCancelled || this.completed) {
      return;
    }
    this.tracking = false;
    this.completed = true;
    const attempt = this.attempt;
    // Leave the full ring over the stopping sweep. Only a cancelled press rewinds.
    // A late animation callback must never clear a subsequent press or toggle VPN.
    try {
      this.getUIContext().animateTo({
        delay: this.motion ? 55 : 0, duration: this.motion ? 190 : 0, curve: Curve.EaseOut,
        onFinish: (): void => {
          if (attempt === this.attempt) {
            this.progress = 0;
          }
        }
      }, (): void => { this.fading = true; });
    } catch {
      this.progress = 0;
    }
    this.onToggle();
  }

  aboutToDisappear(): void {
    this.attempt++;
    this.tracking = false;
    this.holdCancelled = true;
    this.progress = 0;
    this.fading = false;
  }

  private tap(source: SourceType): void {
    if (this.tracking || (source !== SourceType.KEY && (this.completed || this.holdCancelled))) {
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
      Stack() {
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
      .borderRadius(74)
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
      .hitTestBehavior(HitTestMode.None)
      // Keep this layer mounted when the parent flips from Connected to Stopping.
      Stack() {
        Stack() {
          Stack().width(148).height(148).backgroundColor('#26E75269')
            .translate({ y: 148 * (1 - this.progress / 100) })
        }.width(148).height(148).borderRadius(74).clip(true)
        Progress({ value: 0, total: 100, type: ProgressType.Ring })
          .width(158).height(158)
          .color('#E75269')
          .backgroundColor(Color.Transparent)
          .style({ strokeWidth: 4, enableSmoothEffect: false })
          .holdArc(this.progress)
          .animation(this.holdTiming(this.progress))
      }.width(158).height(158)
      .opacity(this.fading ? 0 : 1)
      .hitTestBehavior(HitTestMode.None)
      .accessibilityLevel('no-hide-descendants')
      if (this.protectedMode && this.status !== VpnState.Failed) {
        SymbolGlyph($r('sys.symbol.lock_shield'))
          .fontColor(['#D83B58']).fontSize('23vp').padding(5)
          .backgroundColor($r('app.color.ui_surface')).borderRadius(18)
          .translate({ x: this.progress ? 39 : 48, y: this.progress ? 39 : 48 })
          .animation({ delay: this.progress ? RING_DELAY_MS : 0, duration: this.motion ? RING_DELAY_MS : 0,
            curve: Curve.EaseOut })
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
      // One stable hit target above the face, ring and badges. A parent
      // with HitTestMode.None can still pass a touch to its children.
      Button({ type: ButtonType.Circle, stateEffect: false }) {}
        .width(148).height(148)
        .backgroundColor(Color.Transparent)
        .accessibilityText(this.actionName)
        .onTouch((event: TouchEvent): void => this.trackHold(event))
        .id('hdy-power')
        .onClick((event: ClickEvent): void => this.tap(event.source))
        .parallelGesture(LongPressGesture({ repeat: false, duration: HOLD_MS })
          .onAction((): void => this.confirmHold()))
    }
    .width(148)
    .height(148)
    .scale({ x: this.pressed ? 0.94 : 1, y: this.pressed ? 0.94 : 1 })
  }
}
