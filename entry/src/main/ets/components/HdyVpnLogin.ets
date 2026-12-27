import { USE_FLAT_PANELS } from './Material';

@Component
export struct HdyVpnLogin {
  @Prop protocol: string;
  @Prop @Watch('reset') name: string;
  @Prop @Watch('reset') fingerprint: string;
  @Prop changed: boolean;
  @Prop busy: boolean;
  onSubmit: (username: string, password: string) => void = (_u: string, _p: string): void => {};
  onCancel: () => void = (): void => {};
  @State private user: string = '';
  @State private secret: string = '';
  @State private verified: boolean = false;

  private reset(): void {
    this.user = '';
    this.secret = '';
    this.verified = false;
  }

  aboutToDisappear(): void {
    this.reset();
  }

  private valid(): boolean {
    if (this.busy) {
      return false;
    }
    if (this.fingerprint) {
      return this.verified && /^([a-f0-9]{2}:){31}[a-f0-9]{2}$/i.test(this.fingerprint);
    }
    return this.user.trim().length > 0 && this.user.length <= 256 && this.secret.length > 0 &&
      this.secret.length <= 1024 && !/[\u0000-\u001f\u007f-\u009f]/.test(this.user + this.secret);
  }

  private submit(): void {
    if (this.valid()) {
      this.onSubmit(this.fingerprint ? '' : this.user, this.fingerprint ? '' : this.secret);
      this.reset();
    }
  }

  build() {
    Column({ space: 14 }) {
      Text(this.fingerprint ? (this.changed ? '服务器证书已更换' : '验证服务器证书') :
        (this.protocol === 'sstp-client' ? '登录 SSTP' : '登录 OpenVPN'))
        .fontSize(21).fontWeight(FontWeight.Medium).width('100%').fontColor($r('app.color.ui_text'))
      Text(this.name).fontSize(15).width('100%').wordBreak(WordBreak.BREAK_ALL)
        .fontColor($r('app.color.ui_secondary'))
      if (this.fingerprint) {
        Text(this.changed ? '新指纹与上次不同。请向服务商核实后再继续。' : '请与服务商提供的 SHA-256 指纹逐位核对。')
          .fontSize(15).width('100%').fontColor(this.changed ? $r('app.color.ui_error') : $r('app.color.ui_text'))
        Text(this.fingerprint).width('100%').fontSize(14).fontFamily('monospace')
          .wordBreak(WordBreak.BREAK_ALL).padding(12).borderRadius(14).copyOption(CopyOptions.LocalDevice)
          .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_text')).id('hdy-vpn-fingerprint')
        Row({ space: 8 }) {
          Checkbox().select(this.verified).hitTestBehavior(HitTestMode.None).selectedColor($r('app.color.ui_accent'))
          Text('已核对指纹').fontSize(15).fontColor($r('app.color.ui_text')).layoutWeight(1)
        }.width('100%').height(44).accessibilityGroup(true).accessibilitySelected(this.verified)
        .id('hdy-vpn-verified').onClick((): void => { this.verified = !this.verified; })
      } else {
        TextInput({ placeholder: '用户名', text: this.user }).id('hdy-vpn-user').height(48)
          .backgroundColor($r('app.color.ui_surface')).fontColor($r('app.color.ui_text'))
          .placeholderColor($r('app.color.ui_secondary')).borderRadius(14)
          .maxLength(256).enabled(!this.busy).enableAutoFill(false).enterKeyType(EnterKeyType.Next)
          .onChange((text: string): void => { this.user = text; })
        TextInput({ placeholder: '密码', text: this.secret }).id('hdy-vpn-password').height(48)
          .backgroundColor($r('app.color.ui_surface')).fontColor($r('app.color.ui_text'))
          .placeholderColor($r('app.color.ui_secondary')).borderRadius(14)
          .type(InputType.Password).maxLength(1024).enabled(!this.busy).enableAutoFill(false).copyOption(CopyOptions.None)
          .enterKeyType(EnterKeyType.Done).onChange((text: string): void => { this.secret = text; })
          .onSubmit((): void => this.submit())
      }
      Row({ space: 12 }) {
        Button('取消').id('hdy-vpn-login-cancel').layoutWeight(1).height(48)
          .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
          .onClick((): void => { this.reset(); this.onCancel(); })
        Button(this.fingerprint ? '信任证书' : '继续').id('hdy-vpn-login-submit').layoutWeight(1).height(48)
          .enabled(this.valid())
          .fontColor($r('app.color.ui_control')).backgroundColor($r('app.color.ui_accent'))
          .animation({ duration: 180, curve: Curve.EaseOut }).onClick((): void => this.submit())
      }.width('100%')
    }.padding(22).width('100%').constraintSize({ maxWidth: 430 }).borderRadius(28)
    .backgroundColor(USE_FLAT_PANELS ? $r('app.color.ui_background') : $r('app.color.ui_modal_surface'))
    .border({ width: 0.75, color: $r('app.color.ui_modal_edge'), radius: 28 })
    .shadow({ radius: 30, offsetY: 10, color: '#26081026' })
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.95, y: 0.95 })))
    .id('hdy-vpn-login')
  }
}
