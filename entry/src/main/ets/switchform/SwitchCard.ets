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

  private pending(): boolean {
    return this.state === 'starting' || this.state === 'stopping';
  }

  private connected(): boolean {
    return this.state === 'on' || this.state === 'blocked' || this.state === 'unconfirmed' || this.state === 'stopping';
  }

  private status(): string {
    switch (this.state) {
      case 'on': return this.proxy ? '代理已开' : '已连接';
      case 'starting': return this.proxy ? '启动中' : '连接中';
      case 'stopping': return this.proxy ? '关闭中' : '断开中';
      case 'blocked': return '断网保护';
      case 'unconfirmed': return '状态未知';
      case 'error': return this.proxy ? '启动失败' : '连接失败';
      default: return this.proxy ? '代理已关' : '未连接';
    }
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

  private change(): void {
    if (this.pending()) {
      return;
    }
    if (!this.instance || !this.ticket) {
      this.open();
      return;
    }
    // An explicit target makes two taps on a stale frame idempotent.
    postCardAction(this, {
      action: 'call', abilityName: 'EntryAbility',
      params: {
        method: 'hdySwitch', hdyCard: this.instance, hdyTicket: this.ticket,
        hdyOp: this.connected() ? 'disconnect' : 'connect'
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
    .enabled(!this.pending()).opacity(this.pending() ? 0.88 : 1)
    .animation({ duration: 160, curve: Curve.EaseOut })
    .margin({ right: this.formDimension === 1 ? 7 : 10, top: this.formDimension === 1 ? 0 : 8 })
    .accessibilityText(this.status() + (this.pending() ? '' : this.connected() ? '，断开连接' : '，连接'))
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
      Text('Hiddify').fontColor($r('app.color.ui_text')).fontWeight(FontWeight.Bold)
        .minFontSize(12).maxFontSize(16).maxLines(1)
      this.statusLine(13)
    }
    .justifyContent(FlexAlign.Center).alignItems(HorizontalAlign.Start)
    .width('100%').height('100%').padding({ left: 15, right: 60 })
    .accessibilityText('打开 Hiddify，' + this.status()).onClick((): void => this.open())
  }

  @Builder
  brand() {
    Row({ space: 7 }) {
      Image($r('app.media.hdy_logo')).width(this.formDimension === 2 ? 17 : 19)
        .height(this.formDimension === 2 ? 17 : 19)
        .fillColor($r('app.color.ui_accent')).accessibilityLevel('no')
      Text('Hiddify').fontWeight(FontWeight.Bold).fontColor($r('app.color.ui_text'))
        .minFontSize(11).maxFontSize(this.formDimension === 2 ? 14 : 16).maxLines(1)
      if (this.formDimension === 3 && this.node) {
        Blank()
        this.statusLine(14)
      }
    }
    .width('100%').height(44).padding({ right: this.formDimension === 3 ? 58 : 49 })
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
    .accessibilityText((download ? '下行 ' : '上行 ') + (this.state === 'on' ? (download ? this.down : this.up) : '—'))
  }

  @Builder
  nodeLine(size: number) {
    Text(this.node).fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_text'))
      .width('100%').fontSize(size).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      .id('hdy-card-node')
  }

  @Builder
  expanded() {
    Column() {
      this.brand()
      Blank()
      if (this.formDimension === 3) {
        if (this.node) {
          this.nodeLine(19)
        } else {
          this.statusLine(21)
        }
        Row({ space: 12 }) {
          this.rate(true)
          this.rate(false)
        }
        .width('100%').margin({ top: 9 })
      } else {
        this.statusLine(21)
        if (this.node) {
          Column() {
            this.nodeLine(13)
          }.width('100%').margin({ top: 5 })
        }
      }
    }
    .width('100%').height('100%').alignItems(HorizontalAlign.Start)
    .padding({ left: 16, right: 14, top: 8, bottom: 16 })
    .onClick((): void => this.open())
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
