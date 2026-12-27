const cardStorage: LocalStorage = new LocalStorage();

@Entry(cardStorage)
@Component
struct SwitchCard {
  @LocalStorageProp('ticket') ticket: string = '';
  @LocalStorageProp('instance') instance: string = '';
  @LocalStorageProp('formDimension') formDimension: number = 2;
  @LocalStorageProp('state') state: string = 'off';
  @LocalStorageProp('node') node: string = '';
  @LocalStorageProp('up') up: string = '—';
  @LocalStorageProp('down') down: string = '—';
  @LocalStorageProp('proxy') proxy: boolean = false;
  @LocalStorageProp('profile') profile: string = '';
  @LocalStorageProp('usage') usage: string = '';
  @LocalStorageProp('remote') remote: boolean = false;
  @LocalStorageProp('ping') ping: string = '';
  @LocalStorageProp('feedback') feedback: string = '';
  @LocalStorageProp('buttons') buttons: string[] = [];
  @LocalStorageProp('captions') captions: string[] = [];
  @LocalStorageProp('spoken') spoken: string[] = [];
  @LocalStorageProp('english') english: boolean = false;
  @LocalStorageProp('enabled') lit: string[] = [];

  private pending(): boolean {
    return this.state === 'starting' || this.state === 'stopping';
  }

  private connected(): boolean {
    return this.state === 'on' || this.state === 'blocked' || this.state === 'unconfirmed' || this.state === 'stopping';
  }

  private text(zh: string, en: string): string {
    return this.english ? en : zh;
  }

  private status(): string {
    const compact = this.formDimension === 1;
    switch (this.state) {
      case 'on': return this.proxy ? this.text('代理已开', 'Proxy on') : this.text('已连接', 'Connected');
      case 'starting': return this.proxy ? this.text('启动中', 'Starting') : this.text('连接中', 'Connecting');
      case 'stopping': return this.proxy ? this.text('关闭中', 'Stopping') :
        this.text('断开中', compact ? 'Stopping' : 'Disconnecting');
      case 'blocked': return this.text('断网保护', 'Blocked');
      case 'unconfirmed': return this.text('状态未知', 'Unknown');
      case 'error': return this.text(this.proxy ? '启动失败' : '连接失败', compact ? 'Failed' :
        this.proxy ? 'Start failed' : 'Connection failed');
      default: return this.proxy ? this.text('代理已关', 'Proxy off') : this.text('未连接', compact ? 'VPN off' : 'Disconnected');
    }
  }

  private updateStatus(): string {
    if (this.feedback === 'busy') {
      return this.text('更新中', 'Updating');
    }
    return this.feedback === 'ok' ? this.text('已更新', 'Updated') : this.text('失败', 'Failed');
  }

  private ink(): Resource {
    switch (this.state) {
      case 'on': return $r('app.color.hdy_card_online');
      case 'unconfirmed':
      case 'blocked': return $r('app.color.hdy_card_guard');
      case 'error': return $r('app.color.ui_error');
      case 'starting':
      case 'stopping': return $r('app.color.ui_accent');
      default: return $r('app.color.ui_secondary');
    }
  }

  private open(): void {
    // A router action deliberately carries no permission to change the connection.
    postCardAction(this, { action: 'router', abilityName: 'EntryAbility' });
  }

  private view(target: string): void {
    if (!this.instance || !this.ticket) {
      this.open();
      return;
    }
    postCardAction(this, {
      action: 'router', abilityName: 'EntryAbility',
      params: { hdyCard: this.instance, hdyTicket: this.ticket, hdyView: target }
    });
  }

  private label(key: string, spoken: boolean = false): string {
    const index = this.buttons.indexOf(key);
    const caption = (spoken && this.spoken ? this.spoken[index] : '') || this.captions[index] || '';
    if (!caption || key === 'mode') {
      return caption;
    }
    const on = this.lit.includes(key);
    return spoken ? caption + (on ? this.text('，已开启', ', on') : this.text('，已关闭', ', off')) :
      (on ? '✓' : '') + caption;
  }

  private change(): void {
    if (!this.instance || !this.ticket) {
      this.open();
      return;
    }
    // An explicit target makes two taps on a stale frame idempotent.
    postCardAction(this, {
      action: 'call', abilityName: 'EntryAbility',
      params: {
        method: 'hdySwitch', hdyCard: this.instance, hdyTicket: this.ticket,
        hdyOp: this.pending() ? 'refresh' : this.connected() ? 'disconnect' : 'connect'
      }
    });
  }

  @Builder
  control() {
    // Keep the desktop hit target stable while the circular face changes.
    Button({ type: ButtonType.Capsule }) {
      Stack() {
        Stack()
          .width(43).height(43).borderRadius(22)
          .backgroundColor(this.state === 'blocked' ? $r('app.color.hdy_card_guard_switch') :
            $r('app.color.hdy_card_switch'))
          .opacity(this.connected() ? 0.19 : 0.07)
          .scale({ x: this.connected() ? 1 : 0.94, y: this.connected() ? 1 : 0.94 })
          .animation({ duration: 260, curve: Curve.EaseOut })
        Stack()
          .width(36).height(36).borderRadius(18)
          .backgroundColor(this.state === 'blocked' ? $r('app.color.hdy_card_guard_switch') :
            this.connected() ? $r('app.color.hdy_card_switch') : $r('app.color.hdy_card_idle'))
          .shadow({ radius: this.connected() ? 5 : 2, offsetY: 1,
            color: this.state === 'blocked' ? '#42CF771A' : this.connected() ? '#60455FE9' : '#24455FE9' })
          .animation({ duration: 220, curve: Curve.EaseInOut })
        Stack()
          .width(36).height(36).borderRadius(18)
          .linearGradient({ angle: 145, colors: [['#2EFFFFFF', 0], ['#00FFFFFF', 0.58], ['#100F2392', 1]] })
        SymbolGlyph($r('sys.symbol.power'))
          .fontSize('20vp').fontWeight(FontWeight.Medium).fontColor([$r('app.color.hdy_card_online')])
          .opacity(this.connected() || this.pending() ? 0 : 1)
          .scale({ x: this.connected() ? 0.64 : 1, y: this.connected() ? 0.64 : 1 })
          .animation({ duration: 180, curve: Curve.EaseOut })
        Stack()
          .width(14).height(14).borderRadius(3.5).backgroundColor(Color.White)
          .opacity(this.connected() && !this.pending() ? 1 : 0)
          .scale({ x: this.connected() ? 1 : 0.55, y: this.connected() ? 1 : 0.55 })
          .animation({ duration: 190, curve: Curve.EaseOut })
        if (this.pending()) {
          LoadingProgress().width(20).height(20)
            .color(this.connected() ? Color.White : $r('app.color.hdy_card_online'))
        }
      }
      .width(44).height(44).accessibilityLevel('no').hitTestBehavior(HitTestMode.None)
    }
    .width(52).height(44).padding(0).backgroundColor(Color.Transparent)
    .opacity(this.pending() ? 0.88 : 1)
    .animation({ duration: 160, curve: Curve.EaseOut })
    .margin({ right: this.formDimension === 1 ? 7 : 10, top: this.formDimension === 1 ? 0 : 8 })
    .accessibilityText(this.status() + (this.pending() ? this.text('，刷新状态', ', refresh status') :
      this.connected() ? this.text('，断开连接', ', disconnect') : this.text('，连接', ', connect')))
    .id('hdy-card-switch').onClick((): void => this.change())
  }

  @Builder
  statusLine(size: number) {
    Text(this.status()).fontColor(this.ink()).fontWeight(FontWeight.Medium)
      .minFontSize(11).maxFontSize(size).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      .animation({ duration: 180, curve: Curve.EaseOut })
      .id('hdy-card-status')
  }

  @Builder
  compact() {
    Column({ space: 3 }) {
      Text(this.buttons.length ? this.label(this.buttons[0]) : 'Hiddify')
        .fontColor(this.buttons.length ? $r('app.color.ui_accent') : $r('app.color.ui_text')).fontWeight(FontWeight.Bold)
        .minFontSize(12).maxFontSize(16).maxLines(1)
      this.statusLine(13)
    }
    .justifyContent(FlexAlign.Center).alignItems(HorizontalAlign.Start)
    .width('100%').height('100%').padding({ left: 15, right: 60 })
    .accessibilityText(this.text('打开 Hiddify，', 'Open Hiddify, ') + this.status() +
      (this.buttons.length ? this.text('，', ', ') + this.label(this.buttons[0], true) : ''))
    .onClick((): void => this.view(this.buttons.length ? this.buttons[0] : 'customize'))
  }

  @Builder
  brand() {
    Row({ space: 7 }) {
      Image($r('app.media.hdy_logo')).width(this.formDimension === 2 ? 17 : 19)
        .height(this.formDimension === 2 ? 17 : 19)
        .fillColor($r('app.color.ui_accent')).accessibilityLevel('no')
      Text('Hiddify').fontWeight(FontWeight.Bold).fontColor($r('app.color.ui_text'))
        .minFontSize(11).maxFontSize(this.formDimension === 2 ? 14 : 16).maxLines(1)
      if (this.formDimension === 3) {
        Blank()
        this.statusLine(14)
      }
    }
    .width('100%').height(this.buttons.length ? 39 : 44).padding({ right: this.formDimension === 3 ? 58 : 49 })
    .id('hdy-card-configure').accessibilityText(this.text('自定义桌面卡片', 'Customize card'))
    .onClick((): void => this.view('customize'))
  }

  @Builder
  rate(download: boolean) {
    Row({ space: 5 }) {
      SymbolGlyph(download ? $r('sys.symbol.arrow_down') : $r('sys.symbol.arrow_up'))
        .fontColor([$r('app.color.ui_accent')]).fontSize('15vp').accessibilityLevel('no')
      Text(this.state === 'on' ? (download ? this.down : this.up) : '—')
        .fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_secondary'))
        .minFontSize(11).maxFontSize(15).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }.layoutWeight(1).height(24)
    .accessibilityText((download ? this.text('下行 ', 'Download ') : this.text('上行 ', 'Upload ')) +
      (this.state === 'on' ? (download ? this.down : this.up) : '—'))
  }

  @Builder
  nodeLine(size: number) {
    Text(this.node).fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_text'))
      .layoutWeight(1).fontSize(size).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      .id('hdy-card-node')
  }

  @Builder
  subscription() {
    Row({ space: 3 }) {
      Text(this.profile || this.text('配置文件', 'Profile')).fontColor($r('app.color.ui_secondary'))
        .fontWeight(FontWeight.Medium).minFontSize(11).maxFontSize(13)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1).height('100%')
        .id('hdy-card-profile').accessibilityText(this.text('选择配置文件', 'Select profile'))
        .onClick((): void => this.view('profiles'))
      if (this.remote) {
        if (this.feedback) {
          Text(this.updateStatus())
            .fontColor(this.feedback === 'failed' ? $r('app.color.ui_error') : $r('app.color.ui_accent'))
            .fontSize(12).maxLines(1)
        } else {
          SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize('16vp').fontColor([$r('app.color.ui_accent')])
            .width(34).height('100%').accessibilityText(this.text('更新订阅', 'Update subscription')).id('hdy-card-refresh')
            .onClick((): void => this.view('update'))
        }
      }
    }.width('100%').height(this.buttons.length ? 24 : 28)
  }

  @Builder
  shortcuts() {
    Row({ space: 4 }) {
      ForEach(this.buttons, (key: string) => {
        Text(this.label(key)).maxLines(1).minFontSize(10).maxFontSize(12)
          .fontWeight(FontWeight.Medium).height(28).layoutWeight(1).textAlign(TextAlign.Center)
          .backgroundColor(this.lit.includes(key) ? $r('app.color.ui_container') : $r('app.color.ui_surface'))
          .fontColor(this.lit.includes(key) ? $r('app.color.ui_accent') : $r('app.color.ui_secondary'))
          .borderRadius(15).id('hdy-card-view-' + key)
          .accessibilityText(this.label(key, true))
          .onClick((): void => this.view(key))
      }, (key: string): string => key)
    }.width('100%').height(28).margin({ top: 2 })
  }

  @Builder
  expanded() {
    Column() {
      this.brand()
      Blank()
      if (this.formDimension === 3) {
        Row({ space: 8 }) {
          if (this.node) {
            this.nodeLine(17)
          } else {
            Text(this.text('节点', 'Node')).fontSize(15).fontColor($r('app.color.ui_text')).layoutWeight(1)
          }
          if (this.ping) {
            Text(this.ping).fontSize(13).fontColor($r('app.color.ui_accent')).maxLines(1)
          }
        }.height(this.buttons.length ? 22 : 26).width('100%').onClick((): void => this.view('nodes'))
        Row({ space: 6 }) {
          this.rate(true)
          this.rate(false)
          if (this.usage) {
            Text(this.usage).minFontSize(10).maxFontSize(12).maxLines(1).layoutWeight(1.4)
              .fontColor($r('app.color.ui_secondary')).textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }.width('100%').height(this.buttons.length ? 21 : 24).onClick((): void => this.open())
      } else {
        Row({ space: 4 }) {
          this.statusLine(this.buttons.length ? 14 : 18)
          if (this.ping) {
            Text(this.ping).minFontSize(10).maxFontSize(12).maxLines(1).layoutWeight(1)
              .textAlign(TextAlign.End).fontColor($r('app.color.ui_accent'))
          }
        }.width('100%').height(20).onClick((): void => this.open())
        Row() {
          if (this.node) {
            this.nodeLine(13)
          } else {
            Text(this.text('选择节点', 'Select node')).fontSize(13).fontColor($r('app.color.ui_secondary'))
          }
        }.width('100%').height(20).onClick((): void => this.view('nodes'))
        if (this.usage && !this.buttons.length) {
          Text(this.usage).minFontSize(10).maxFontSize(12).maxLines(1).fontColor($r('app.color.ui_secondary'))
        }
      }
      this.subscription()
      if (this.buttons.length) {
        this.shortcuts()
      }
    }
    .width('100%').height('100%').alignItems(HorizontalAlign.Start)
    .padding({ left: 14, right: 12, top: 5, bottom: this.buttons.length ? 7 : 10 })
  }

  build() {
    // Keep the button and the router as siblings. A switch press must not
    // bubble through a whole-card click handler and launch the foreground UI.
    Stack({ alignContent: this.formDimension === 1 ? Alignment.End : Alignment.TopEnd }) {
      if (this.formDimension === 1) {
        this.compact()
      } else {
        Image($r('app.media.hdy_world_map')).width('100%').height('100%')
          .sourceSize({ width: 384, height: 182 }).objectFit(ImageFit.Cover)
          .opacity(this.state === 'on' ? 0.095 : 0.055)
          .animation({ duration: 260, curve: Curve.EaseOut })
          .accessibilityLevel('no').hitTestBehavior(HitTestMode.None)
        this.expanded()
      }
      this.control()
    }
    .width('100%').height('100%')
    .linearGradient({ angle: 132, colors: [
      [$r('app.color.hdy_card_paper'), 0],
      [this.state === 'on' ? $r('app.color.hdy_card_live') : $r('app.color.hdy_card_sky'), 1]
    ] })
  }
}
