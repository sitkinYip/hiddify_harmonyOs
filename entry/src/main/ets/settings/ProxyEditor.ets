import { image } from '@kit.ImageKit';
import { uiMaterial } from '@kit.ArkUI';
import { nodeMaterial } from '../components/Material';
import { copyProfileText, profileQr } from '../profiles/ProfileOutput';
import { HdyChoice, HdyField, HdySetting } from './SettingsWidgets';
import { AppSettings, copySettings, localProxyOpen, splitEntries, validateListeners } from './SettingsStore';
import { proxyLink, proxyPassword, sharingAddress } from './ProxyLinks';

@Component
export struct HdyServiceMode {
  @Prop config: AppSettings;
  @Prop connected: boolean = false;
  @State private confirming: boolean = false;
  onCommit: (next: AppSettings) => void = (): void => {};
  onOpen: () => void = (): void => {};

  private select(mode: string): void {
    if (this.confirming || this.config.killSwitch || (this.config.serviceMode ?? 'tun') === mode) {
      return;
    }
    if (mode === 'proxy' && this.connected) {
      this.confirming = true;
      this.getUIContext().showAlertDialog({
        title: '切换到代理模式？',
        message: '系统 VPN 将断开。只有手动配置本机代理的应用会继续使用代理。',
        primaryButton: { value: '取消', action: (): void => { this.confirming = false; } },
        secondaryButton: { value: '切换', action: (): void => {
          this.confirming = false;
          this.saveMode(mode);
        } },
        cancel: (): void => { this.confirming = false; }
      });
      return;
    }
    this.saveMode(mode);
  }

  private saveMode(mode: string): void {
    if (this.config.killSwitch) {
      return;
    }
    const next = copySettings(this.config);
    next.serviceMode = mode;
    if (mode === 'proxy' && !next.allowConnectionFromLan) {
      next.enableMixedPort = true;
    }
    this.onCommit(next);
    if (mode === 'proxy' && !next.hideLocalProxyOnPick) {
      this.onOpen();
    }
  }

  build() {
    Column({ space: 8 }) {
      Text(this.config.killSwitch ? '断网保护需要 VPN 模式' : '服务模式')
        .fontSize(15).fontColor($r('app.color.ui_secondary')).margin({ left: 4 })
      HdyChoice({ options: ['tun', 'proxy'], labels: ['VPN', '代理'], choice: this.config.serviceMode ?? 'tun',
        onPick: (mode: string): void => this.select(mode) })
        .enabled(!this.config.killSwitch && !this.confirming).opacity(this.config.killSwitch ? 0.55 : 1)
        .id('hdy-service-mode')
    }
    .width('100%').alignItems(HorizontalAlign.Start).padding({ top: 8, bottom: 10 })
  }
}

@Component
export struct HdyLanSharing {
  @Prop config: AppSettings;
  @State private warning: string = '';
  onCommit: (next: AppSettings) => void = (): void => {};
  onOpen: () => void = (): void => {};

  private change(): void {
    this.warning = '';
    if (this.config.allowConnectionFromLan) {
      const next = copySettings(this.config);
      next.allowConnectionFromLan = false;
      if (next.serviceMode === 'proxy' && next.enableMixedPort === false) {
        next.enableMixedPort = true;
      }
      this.onCommit(next);
      return;
    }
    this.getUIContext().showAlertDialog({
      title: '开启局域网共享？',
      message: '同一网络中的设备可以通过这台手机上网。共享会在切换网络和下次连接后继续生效。请只将密码交给信任的人。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '开启', action: (): void => { this.enableSharing(); } }
    });
  }

  private async enableSharing(): Promise<void> {
    try {
      const secret = this.config.lanSharingPassword || await proxyPassword();
      const next = copySettings(this.config);
      next.lanSharingPassword = next.lanSharingPassword || secret;
      next.allowConnectionFromLan = true;
      this.onCommit(next);
    } catch {
      this.warning = '无法生成密码，请先手动设置';
    }
  }

  build() {
    Row({ space: 10 }) {
      Row({ space: 14 }) {
        SymbolGlyph($r('sys.symbol.wifi_router')).fontSize('22vp').fontColor([$r('app.color.ui_secondary')])
        Column({ space: 4 }) {
          Text('局域网共享').fontSize(16).fontColor($r('app.color.ui_text'))
          if (this.warning) {
            Text(this.warning).fontSize(14).fontColor($r('app.color.ui_error'))
          }
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        SymbolGlyph($r('sys.symbol.qrcode')).fontSize('22vp').fontColor([$r('app.color.ui_accent')])
          .opacity(this.config.allowConnectionFromLan ? 1 : 0.5)
          .animation({ duration: 180, curve: Curve.EaseOut })
      }
      .layoutWeight(1).constraintSize({ minHeight: 50 }).onClick(this.onOpen)
      .id('hdy-lan-qr').accessibilityText('局域网共享二维码')
      Row() {
        Toggle({ type: ToggleType.Switch, isOn: !!this.config.allowConnectionFromLan })
          .selectedColor($r('app.color.ui_accent')).focusable(false).hitTestBehavior(HitTestMode.None)
      }
      .height(48).onClick((): void => this.change()).id('hdy-lan-toggle')
      .accessibilityText(this.config.allowConnectionFromLan ? '关闭局域网共享' : '开启局域网共享')
    }
    .width('100%').padding(4)
  }
}

@Component
export struct HdyProxyEditor {
  @Prop config: AppSettings;
  onCommit: (next: AppSettings) => void = (): void => {};
  onOpen: (lan: boolean) => void = (): void => {};
  @State private field: string = '';
  @State private draft: string = '';
  @State private errorText: string = '';

  private edit(field: string, value: string): void {
    this.draft = value;
    this.errorText = '';
    this.getUIContext().animateTo({ duration: 190, curve: Curve.EaseOut }, (): void => {
      this.field = field;
    });
  }

  private apply(next: AppSettings): void {
    this.errorText = validateListeners(next);
    if (this.errorText) {
      return;
    }
    this.onCommit(next);
    this.edit('', '');
  }

  private async toggle(key: string, enabled: boolean): Promise<void> {
    let next = copySettings(this.config);
    if (key === 'local') {
      if (!enabled && next.serviceMode === 'proxy' && !next.allowConnectionFromLan) {
        this.edit('local', String(next.mixedPort));
        this.errorText = '代理模式至少需要开启一个端口';
        return;
      }
      next.enableMixedPort = enabled;
    } else if (key === 'vpn') {
      next.localProxyInVpn = enabled;
      if (enabled) {
        next.enableMixedPort = true;
      }
    } else {
      if (enabled && !next.lanSharingPassword) {
        try {
          const secret = await proxyPassword();
          next = copySettings(this.config);
          next.lanSharingPassword = next.lanSharingPassword || secret;
        } catch {
          this.edit('password', '');
          this.errorText = '无法生成密码，请手动设置';
          return;
        }
      }
      next.localProxyAuth = enabled;
    }
    this.apply(next);
  }

  private save(): void {
    const next = copySettings(this.config);
    const value = this.draft.trim();
    if (this.field === 'password') {
      next.lanSharingPassword = value;
      if (!value) {
        if (next.localProxyAuth || next.allowConnectionFromLan) {
          this.errorText = '请先关闭局域网共享和本机代理认证，再移除密码';
          return;
        }
        this.getUIContext().showAlertDialog({
          title: '移除代理密码？',
          message: '再次开启局域网共享或本机代理认证时，会生成新密码。',
          primaryButton: { value: '取消', action: (): void => {} },
          secondaryButton: { value: '移除', fontColor: $r('app.color.ui_error'), action: (): void => this.apply(next) }
        });
        return;
      }
    } else if (this.field === 'sources') {
      next.lanSharingAllowedIps = splitEntries(value);
    } else if (this.field === 'local') {
      next.mixedPort = /^\d+$/.test(value) ? Number(value) : 0;
    } else {
      next.lanSharingPort = /^\d+$/.test(value) ? Number(value) : 0;
    }
    this.apply(next);
  }

  private async generate(): Promise<void> {
    try {
      const secret = await proxyPassword();
      if (this.field !== 'password') {
        return;
      }
      this.draft = secret;
      this.errorText = '';
    } catch {
      this.errorText = '无法生成密码，请手动设置';
    }
  }

  @Builder
  editing(label: string) {
    Column({ space: 8 }) {
      if (this.field === 'password') {
        TextInput({ text: this.draft, placeholder: '至少 4 个字符' })
          .type(InputType.Password).enableAutoFill(false).maxLength(255).height(48)
          .backgroundColor($r('app.color.ui_surface')).id('hdy-proxy-secret-input')
          .onChange((value: string): void => { this.draft = value; })
      } else {
        HdyField({ label: label, textValue: this.draft, multiple: this.field === 'sources',
          numeric: this.field !== 'sources', hint: this.field === 'sources' ? 'IP 或 CIDR，用逗号分隔' : '1–65535',
          onEdit: (value: string): void => { this.draft = value; } })
      }
      if (this.errorText) {
        Text(this.errorText).fontSize(14).fontColor($r('app.color.ui_error'))
      }
      Row({ space: 8 }) {
        if (this.field === 'password') {
          Button('随机生成').fontSize(14).height(44).fontColor($r('app.color.ui_accent'))
            .backgroundColor(Color.Transparent).onClick((): void => { this.generate(); })
        }
        Blank()
        Button('取消').fontSize(14).height(44).fontColor($r('app.color.ui_accent'))
          .backgroundColor(Color.Transparent).onClick((): void => this.edit('', ''))
        Button('保存').fontSize(14).height(44).fontColor($r('app.color.ui_accent'))
          .backgroundColor($r('app.color.ui_container')).onClick((): void => this.save()).id('hdy-proxy-save')
      }.width('100%')
    }
    .width('100%').padding({ bottom: 8 })
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -6 })))
  }

  @Builder
  heading(text: string) {
    Text(text).fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_accent'))
      .margin({ top: 18, bottom: 4, left: 4 })
  }

  build() {
    Column() {
      this.heading('本机代理')
      HdySetting({ label: 'HTTP / SOCKS 混合端口', icon: $r('sys.symbol.link'),
        summary: String(this.config.mixedPort ?? 12334) +
          (this.config.serviceMode !== 'proxy' && !this.config.localProxyInVpn ? ' · VPN 模式下关闭' : ''),
        onOpen: (): void => this.edit('local', String(this.config.mixedPort ?? 12334)) }).id('hdy-mixed-port')
      if (this.field === 'local') {
        this.editing('本机端口')
      }
      HdySetting({ label: '启用混合端口', icon: $r('sys.symbol.network_acceleration'),
        switchRow: true, checked: this.config.enableMixedPort !== false,
        onSwitch: (enabled: boolean): void => { this.toggle('local', enabled); } }).id('hdy-mixed-toggle')
      if (this.config.serviceMode !== 'proxy') {
        HdySetting({ label: 'VPN 模式下同时开启', icon: $r('sys.symbol.lock_shield'),
          switchRow: true, checked: !!this.config.localProxyInVpn,
          onSwitch: (enabled: boolean): void => { this.toggle('vpn', enabled); } }).id('hdy-mixed-vpn')
      }
      HdySetting({ label: '本机代理需要密码', icon: $r('sys.symbol.lock'),
        switchRow: true, checked: !!this.config.localProxyAuth,
        onSwitch: (enabled: boolean): void => { this.toggle('auth', enabled); } }).id('hdy-mixed-auth')
      if (localProxyOpen(this.config)) {
        HdySetting({ label: '本机连接信息', icon: $r('sys.symbol.info_circle'),
          onOpen: (): void => this.onOpen(false) }).id('hdy-local-info')
      }
      this.heading('局域网')
      HdyLanSharing({ config: this.config, onCommit: this.onCommit, onOpen: (): void => this.onOpen(true) })
      HdySetting({ label: '共享端口', icon: $r('sys.symbol.link'),
        summary: String(this.config.lanSharingPort ?? 12338),
        onOpen: (): void => this.edit('lan', String(this.config.lanSharingPort ?? 12338)) }).id('hdy-lan-port')
      if (this.field === 'lan') {
        this.editing('共享端口')
      }
      HdySetting({ label: '允许连接的 IP', icon: $r('sys.symbol.wifi'),
        summary: this.config.lanSharingAllowedIps?.length ? this.config.lanSharingAllowedIps.join(', ') : '所有私有地址',
        onOpen: (): void => this.edit('sources', (this.config.lanSharingAllowedIps ?? []).join(', ')) })
        .id('hdy-lan-sources')
      if (this.field === 'sources') {
        this.editing('留空允许所有私有地址，本机始终允许')
      }
      HdySetting({ label: '代理密码', icon: $r('sys.symbol.lock'),
        summary: this.config.lanSharingPassword === undefined ? '首次启用时生成' :
          this.config.lanSharingPassword ? 'hiddify · ••••••••' : '无密码',
        onOpen: (): void => this.edit('password', this.config.lanSharingPassword ?? '') }).id('hdy-proxy-secret')
      if (this.field === 'password') {
        this.editing('代理密码')
      }
    }
    .alignItems(HorizontalAlign.Start).width('100%')
  }
}

@Component
export struct HdyProxyDetails {
  @Prop @Watch('refresh') config: AppSettings;
  @Prop lan: boolean = false;
  @Prop connected: boolean = false;
  onCommit: (next: AppSettings) => void = (): void => {};
  @State private other: boolean = false;
  @State private host: string = '';
  @State private bitmap: image.PixelMap | undefined = undefined;
  @State private qrError: string = '';
  @State private revealed: boolean = false;
  @State private pending: boolean = false;
  private surface: uiMaterial.Material | undefined = nodeMaterial();
  private generation: number = 0;

  aboutToAppear(): void {
    this.other = this.lan;
    this.refresh();
  }

  aboutToDisappear(): void {
    ++this.generation;
    this.releaseQr();
  }

  private releaseQr(): void {
    const old = this.bitmap;
    this.bitmap = undefined;
    old?.release().catch((): void => {});
  }

  private port(): number {
    return this.other ? this.config.lanSharingPort ?? 12338 : this.config.mixedPort ?? 12334;
  }

  private password(): string {
    return this.other || this.config.localProxyAuth ? this.config.lanSharingPassword ?? '' : '';
  }

  private refresh(): void {
    this.revealed = false;
    this.qrError = '';
    this.releaseQr();
    const id = ++this.generation;
    this.host = this.other ? '' : '127.0.0.1';
    this.pending = this.other && !!this.config.allowConnectionFromLan;
    if (this.pending) {
      this.render(id);
    }
  }

  private async render(id: number): Promise<void> {
    try {
      const address = await sharingAddress();
      if (id !== this.generation) {
        return;
      }
      this.host = address;
      if (!address) {
        this.qrError = '没有可用的局域网地址，请连接 Wi-Fi 后刷新';
        return;
      }
      const bitmap = await profileQr('#profile-title: LAN only\n' + proxyLink(address, this.port(), this.password()));
      if (id === this.generation) {
        this.bitmap = bitmap;
      } else {
        await bitmap.release();
      }
    } catch {
      if (id === this.generation) {
        this.qrError = '无法生成二维码，请复制链接';
      }
    } finally {
      if (id === this.generation) {
        this.pending = false;
      }
    }
  }

  private async copy(telegram: boolean): Promise<void> {
    try {
      await copyProfileText(proxyLink(this.host, this.port(), this.password(), telegram));
      this.getUIContext().getPromptAction().showToast({ message: '已复制代理链接' });
    } catch {
      this.qrError = '复制失败，请重试';
    }
  }

  @Builder
  item(label: string, value: string) {
    Row({ space: 12 }) {
      Text(label).fontSize(15).fontColor($r('app.color.ui_secondary'))
      Text(value).fontSize(16).fontFamily('monospace').fontColor($r('app.color.ui_text'))
        .layoutWeight(1).textAlign(TextAlign.End).wordBreak(WordBreak.BREAK_ALL)
    }.width('100%').constraintSize({ minHeight: 36 })
  }

  build() {
    Column({ space: 12 }) {
      HdyChoice({ options: ['local', 'lan'], labels: ['本机', '其他设备'], choice: this.other ? 'lan' : 'local',
        onPick: (mode: string): void => {
          this.other = mode === 'lan';
          this.refresh();
        } })
      if (this.other) {
        HdyLanSharing({ config: this.config, onCommit: this.onCommit, onOpen: (): void => this.refresh() })
        if (this.pending) {
          LoadingProgress().height(42).width(42).color($r('app.color.ui_accent'))
        } else if (this.bitmap) {
          Image(this.bitmap).height(210).width(210).objectFit(ImageFit.Contain)
            .borderRadius(16).backgroundColor(Color.White).id('hdy-lan-code')
            .accessibilityText('其他设备可扫描此码添加局域网代理')
            .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 6 })))
        }
        if (this.config.allowConnectionFromLan) {
          Button('刷新地址').height(44).fontSize(14).backgroundColor(Color.Transparent)
            .fontColor($r('app.color.ui_accent')).enabled(!this.pending).onClick((): void => this.refresh())
        }
      } else {
        Text('在需要代理的应用中选择 HTTP 或 SOCKS5，填写下方地址和端口。其他应用仍使用原网络。')
          .fontSize(15).lineHeight(22).fontColor($r('app.color.ui_secondary')).width('100%')
      }
      if (this.qrError) {
        Text(this.qrError).fontSize(14).fontColor($r('app.color.ui_error'))
      }
      if ((this.other && this.config.allowConnectionFromLan && this.host) || !this.other) {
        if (!this.other && !localProxyOpen(this.config)) {
          Text('本机端口已关闭，请在入站设置中开启').fontSize(14).fontColor($r('app.color.ui_error'))
        } else if (!this.connected) {
          Text('连接后可用').fontSize(14).fontColor($r('app.color.ui_secondary'))
        }
        Column() {
          this.item('服务器', this.host)
          this.item('端口', String(this.port()))
          if (this.password()) {
            this.item('用户名', 'hiddify')
            this.item('密码', this.revealed ? this.password() : '••••••••')
            Button(this.revealed ? '隐藏密码' : '显示密码').height(44).fontSize(14)
              .fontColor($r('app.color.ui_accent')).backgroundColor(Color.Transparent)
              .onClick((): void => { this.revealed = !this.revealed; })
          } else {
            this.item('认证', '无密码')
          }
        }
        .alignItems(HorizontalAlign.End).padding(14).borderRadius(22)
        .backgroundColor($r('app.color.ui_surface')).systemMaterial(this.surface)
        Row({ space: 8 }) {
          Button('复制链接').height(46).layoutWeight(1).fontSize(15)
            .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_container'))
            .onClick((): void => { this.copy(false); })
          Button('复制 Telegram 链接').height(46).layoutWeight(1.3).fontSize(14)
            .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_container'))
            .onClick((): void => { this.copy(true); })
        }.width('100%')
      }
      if (!this.other && this.config.serviceMode === 'proxy') {
        HdySetting({ label: '切换模式时不再提示', icon: $r('sys.symbol.info_circle'),
          switchRow: true, checked: !!this.config.hideLocalProxyOnPick,
          onSwitch: (enabled: boolean): void => {
            const next = copySettings(this.config);
            next.hideLocalProxyOnPick = enabled;
            this.onCommit(next);
          } })
      }
    }.width('100%').padding({ top: 8, bottom: 12 })
  }
}
