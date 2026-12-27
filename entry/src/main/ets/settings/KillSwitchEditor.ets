import { AppSettings, copySettings } from './SettingsStore';
import { HdySetting } from './SettingsWidgets';

export const KILL_ROSE: string = '#E5484D';

@Component
export struct HdyKillSwitch {
  @Prop @Watch('restartTips') config: AppSettings;
  @Prop quick: boolean = false;
  onCommit: (next: AppSettings) => void = (_next: AppSettings): void => {};
  @State private tip: number = 0;
  private visible: boolean = false;
  private timer: number = -1;

  aboutToDisappear(): void {
    this.visible = false;
    clearInterval(this.timer);
  }

  private restartTips(): void {
    clearInterval(this.timer);
    this.tip = 0;
    if (this.quick && this.visible && this.config.killSwitch) {
      this.timer = setInterval((): void => {
        this.tip = (this.tip + 1) % (this.config.killSwitchHold === false ? 2 : 3);
      }, 5000);
    }
  }

  private quickTip(): string {
    if (this.config.killSwitch && this.tip === 1) {
      return this.config.killSwitchCustomRouting ? '按原有分流规则连接' : '暂停国内直连';
    }
    if (this.config.killSwitch && this.tip === 2 && this.config.killSwitchHold !== false) {
      return '长按首页连接按钮断开';
    }
    return '代理中断时阻断 VPN 流量';
  }

  private routingHint(): string {
    return this.config.killSwitchCustomRouting ?
      '按原有分流规则连接。直连网站可以看到你的真实 IP。' :
      '开启保护后暂停国内直连。手动直连规则和默认出站仍然生效。';
  }

  private confirm(custom: boolean): void {
    const hold = this.config.killSwitchHold === false ? '' : '长按首页连接按钮可断开。';
    const warning = '系统 VPN 接管后，代理连接失败或重连时会暂停联网。分应用路由排除的应用不受保护。\n\n' +
      this.routingHint() + '\n\n' + hold + '划掉 Hiddify 或系统结束 VPN 后，保护随之解除。';
    this.getUIContext().showAlertDialog({
      title: custom ? '允许自定义分流？' : '开启断网保护？',
      message: custom ? '国内直连和其他分流规则会照常生效。直连的网站可以看到你的真实 IP 和所在网络。' : warning,
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: {
        value: custom ? '允许' : '开启', fontColor: $r('app.color.ui_error'),
        action: (): void => {
          const next = copySettings(this.config);
          if (custom) {
            next.killSwitchCustomRouting = true;
          } else {
            next.serviceMode = 'tun';
            next.killSwitch = true;
          }
          this.onCommit(next);
        }
      }
    });
  }

  private toggle(enabled: boolean): void {
    if (enabled) {
      this.confirm(false);
      return;
    }
    const next = copySettings(this.config);
    next.killSwitch = false;
    this.onCommit(next);
  }

  private change(key: string, enabled: boolean): void {
    const next = copySettings(this.config);
    if (key === 'routing') {
      if (enabled) {
        this.confirm(true);
        return;
      }
      next.killSwitchCustomRouting = false;
    } else if (key === 'lan') {
      next.killSwitchAllowLan = enabled;
    } else if (key === 'hold') {
      next.killSwitchHold = enabled;
    } else {
      next.killSwitchInQuickSettings = enabled;
    }
    this.onCommit(next);
  }

  @Builder
  master() {
    Row({ space: 14 }) {
      Stack() {
        SymbolGlyph(this.config.killSwitch ? $r('sys.symbol.lock_shield_fill') : $r('sys.symbol.lock_shield'))
          .fontSize('32vp')
          .fontColor([this.config.killSwitch ? KILL_ROSE : $r('app.color.ui_secondary')])
          .accessibilityLevel('no')
      }
      .width(48).height(48).borderRadius(24)
      .backgroundColor(this.config.killSwitch ? '#29E5484D' : Color.Transparent)
      .animation({ duration: 320, curve: Curve.EaseOut })
      Column({ space: 4 }) {
        Text(this.config.killSwitch ? '已开启' : '已关闭')
          .fontSize(14).fontWeight(FontWeight.Medium)
          .fontColor(this.config.killSwitch ? $r('app.color.ui_error') : $r('app.color.ui_secondary'))
        Text(this.config.killSwitch ? '代理中断时暂停联网' : '代理中断时不拦截流量')
          .fontSize(16).fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_text'))
      }
      .alignItems(HorizontalAlign.Start).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.config.killSwitch ?? false })
        .selectedColor(KILL_ROSE)
        .accessibilityLevel('no').focusable(false).hitTestBehavior(HitTestMode.None)
    }
    .width('100%').padding({ top: 20, bottom: 20, left: 16, right: 14 })
    .borderRadius(24)
    .backgroundColor(this.config.killSwitch ? Color.Transparent : $r('app.color.ui_surface'))
    .linearGradient({
      direction: GradientDirection.RightBottom,
      colors: [[this.config.killSwitch ? '#38E5484D' : '#00000000', 0],
        [this.config.killSwitch ? '#0FE5484D' : '#00000000', 1]]
    })
    .border({ width: 1, color: this.config.killSwitch ? '#73E5484D' : $r('app.color.ui_divider'), radius: 24 })
    .animation({ duration: 380, curve: Curve.EaseOut })
    .id('hdy-kill-switch')
    .accessibilityGroup(true)
    .accessibilityText(this.config.killSwitch ? '断网保护已开启，点按关闭' : '断网保护已关闭，点按开启')
    .onClick((): void => this.toggle(!this.config.killSwitch))
  }

  @Builder
  point(icon: Resource, text: string) {
    Row({ space: 14 }) {
      SymbolGlyph(icon).fontSize('20vp').fontColor([KILL_ROSE]).accessibilityLevel('no')
      Text(text).fontSize(14).fontColor($r('app.color.ui_secondary')).layoutWeight(1)
    }
    .width('100%').padding({ top: 7, bottom: 7, left: 4, right: 4 })
  }

  @Builder
  options() {
    HdySetting({ icon: $r('sys.symbol.wifi_router'), label: '允许访问局域网',
      summary: '阻断期间仍可访问路由器、打印机等本地设备',
      switchRow: true, switchTint: KILL_ROSE, checked: this.config.killSwitchAllowLan ?? true,
      onSwitch: (enabled: boolean): void => this.change('lan', enabled) })
      .id('hdy-kill-lan')
    HdySetting({ icon: $r('sys.symbol.network_acceleration'), label: '允许自定义分流',
      summary: '开启后保留国内直连设置',
      switchRow: true, switchTint: KILL_ROSE, checked: this.config.killSwitchCustomRouting ?? false,
      onSwitch: (enabled: boolean): void => this.change('routing', enabled) })
      .id('hdy-kill-routing')
    HdySetting({ icon: $r('sys.symbol.hand_tap'), label: '长按断开',
      summary: '轻点首页连接按钮不会断开 VPN',
      switchRow: true, switchTint: KILL_ROSE, checked: this.config.killSwitchHold ?? true,
      onSwitch: (enabled: boolean): void => this.change('hold', enabled) })
      .id('hdy-kill-hold')
    HdySetting({ icon: $r('sys.symbol.slider_horizontal_2'), label: '在快速设置中显示',
      summary: this.config.quickItems.length ? '保护开启时始终显示' : '请先添加其他快速设置项',
      switchRow: true, switchTint: KILL_ROSE, checked: this.config.killSwitchInQuickSettings ?? false,
      onSwitch: (enabled: boolean): void => this.change('quick', enabled) })
      .enabled(this.config.quickItems.length > 0)
      .id('hdy-kill-quick')
  }

  build() {
    if (this.quick) {
      HdySetting({ label: '断网保护', icon: $r('sys.symbol.lock_shield'),
        iconTint: this.config.killSwitch ? KILL_ROSE : '', summary: this.quickTip(),
        switchRow: true, switchTint: KILL_ROSE, checked: this.config.killSwitch ?? false,
        onSwitch: (enabled: boolean): void => this.toggle(enabled) })
        .id('hdy-quick-kill')
        .onVisibleAreaChange([0], (visible: boolean): void => {
          this.visible = visible;
          this.restartTips();
        })
    } else {
      Column() {
        this.master()
        Blank().height(10)
        this.point($r('sys.symbol.lock'), '仅保护进入系统 VPN 的流量。分应用路由排除的应用不受保护。')
        this.point($r('sys.symbol.worldclock'), this.routingHint())
        this.point($r('sys.symbol.wifi_slash'), '主动断开、划掉 Hiddify 或系统结束 VPN 后，保护随之解除。')
        Divider().color($r('app.color.ui_divider')).margin({ top: 14, bottom: 6 })
        this.options()
      }
      .width('100%').padding({ top: 8 })
    }
  }
}
