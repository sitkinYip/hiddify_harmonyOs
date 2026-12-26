import { uiMaterial } from '@kit.ArkUI';
import { RouteProbe, RouteProbeReply, routeIssue, routeFailure, routeProcess, bypassesVpn, validRoute } from '../vpn/RouteProbe';
import { chainLabel } from './ConnectionFeed';
import { nodeMaterial } from './Material';

export interface RoutePlan {
  target: string;
  number: number;
}

interface RouteField {
  key: string;
  title: string;
  value: string;
  failed?: boolean;
  accent?: boolean;
}

@Component
export struct HdyRouteTest {
  @Prop @Watch('start') plan: RoutePlan;
  @Prop names: string[];
  @Prop chainNode: string;
  @Prop apps: string[];
  @Prop appMode: string;
  @Prop self: string;
  request: (raw: string) => Promise<string> = (_raw: string) => Promise.resolve('{"code":19}');
  dismiss: () => void = (): void => {};
  @State private source: string = '';
  @State private network: string = 'tcp';
  @State private busy: boolean = false;
  @State private errorText: string = '';
  @State private bypass: boolean = false;
  @State private result: RouteProbe | undefined = undefined;
  private revision: number = 0;
  private readonly material: uiMaterial.Material | undefined = nodeMaterial();

  aboutToAppear(): void {
    this.start();
  }

  aboutToDisappear(): void {
    this.revision++;
  }

  private clear(): void {
    this.revision++;
    this.result = undefined;
    this.errorText = '';
    this.bypass = false;
    this.busy = false;
  }

  private start(): void {
    this.source = '';
    this.network = 'tcp';
    this.clear();
    this.test();
  }

  private async test(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.clear();
    const source = this.source.trim();
    if (!this.plan.target) {
      this.errorText = routeIssue(20);
      return;
    }
    if (!routeProcess(source)) {
      this.errorText = '请输入完整包名，如 com.example.app';
      return;
    }
    if (bypassesVpn(source, this.appMode, this.apps, this.self)) {
      this.bypass = true;
      return;
    }
    this.busy = true;
    const token = this.revision;
    try {
      const raw = await this.request(JSON.stringify({ op: 'routeTest', target: this.plan.target,
        process: source, network: this.network }));
      if (token !== this.revision) {
        return;
      }
      const reply = JSON.parse(raw) as RouteProbeReply;
      if (reply.code !== 0 || !reply.route || !validRoute(reply.route)) {
        this.errorText = routeIssue(reply.code);
      } else {
        this.result = reply.route;
      }
    } catch {
      if (token === this.revision) {
        this.errorText = routeIssue(12);
      }
    } finally {
      if (token === this.revision) {
        this.busy = false;
      }
    }
  }

  @Builder
  field($$: RouteField) {
    Column({ space: 3 }) {
      Text($$.title).fontSize(13).fontColor($r('app.color.ui_secondary'))
      Text($$.value).fontSize(15).fontColor($$.failed ? $r('app.color.ui_error') :
        ($$.accent ? $r('app.color.ui_accent') : $r('app.color.ui_text')))
        .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice).id('hdy-route-' + $$.key)
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  details() {
    if (this.result) {
      Column({ space: 10 }) {
        Text(this.result.destination + (this.result.inbound ? ' · ' + this.result.inbound : ''))
          .fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_text'))
          .wordBreak(WordBreak.BREAK_ALL).copyOption(CopyOptions.LocalDevice).id('hdy-route-destination')
        if (this.result.addresses.length || this.result.dnsFailure) {
          this.field({ key: 'dns', title: 'DNS 应答', failed: !this.result.addresses.length,
            value: this.result.addresses.length ? this.result.addresses.join('、') :
              routeFailure(this.result.dnsFailure, true) })
        }
        if (this.result.addresses.length || this.result.dnsFailure || this.result.dnsRules.length) {
          this.field({ key: 'dns-rules', title: 'DNS 规则',
            value: this.result.dnsRules.join('\n') || '默认解析' })
        }
        if (this.result.servers.length) {
          this.field({ key: 'servers', title: 'DNS 服务器', value: this.result.servers.join('、') })
        }
        this.field({ key: 'rule', title: '路由规则', value: this.result.rule || '默认出站' })
        if (this.result.hijack) {
          this.field({ key: 'chain', title: '出站', value: '由内置 DNS 接管', accent: true })
        } else if (this.result.rejection) {
          this.field({ key: 'reject', title: '未放行', value: routeFailure(this.result.rejection), failed: true })
        } else {
          this.field({ key: 'chain', title: '出站',
            value: chainLabel(this.result.chain, this.names, this.chainNode), accent: true })
        }
        Text('试算仅查询 DNS，不打开目标。协议嗅探和负载均衡以实际连接为准。')
          .fontSize(13).fontColor($r('app.color.ui_secondary'))
      }
      .width('100%').alignItems(HorizontalAlign.Start)
      .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 6 })))
    }
  }

  build() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Text(this.plan.target || '路由试算').fontSize(17).fontWeight(FontWeight.Medium)
          .maxLines(2).wordBreak(WordBreak.BREAK_ALL).textOverflow({ overflow: TextOverflow.Ellipsis })
          .fontColor($r('app.color.ui_text')).layoutWeight(1)
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize('16vp').fontColor([$r('app.color.ui_secondary')])
        }
        .backgroundColor(Color.Transparent).width(44).height(44).id('hdy-route-close')
        .accessibilityText('关闭试算').onClick((): void => this.dismiss())
      }.width('100%')
      if (this.plan.target) {
        Row({ space: 6 }) {
          TextInput({ text: this.source, placeholder: '来源包名（可选）' })
            .id('hdy-route-process').layoutWeight(1).height(44).fontSize(14).maxLength(128)
            .enableAutoFill(false).enterKeyType(EnterKeyType.Search)
            .fontColor($r('app.color.ui_text')).backgroundColor($r('app.color.ui_surface'))
            .onChange((text: string): void => {
              this.source = text;
              this.clear();
            }).onSubmit((): void => { this.test(); })
          Select([{ value: 'TCP' }, { value: 'UDP' }]).selected(this.network === 'tcp' ? 0 : 1)
            .value(this.network.toUpperCase()).height(44).font({ size: 14 }).id('hdy-route-network')
            .onSelect((index: number): void => {
              this.network = index === 1 ? 'udp' : 'tcp';
              this.clear();
            })
          Button('复测').height(44).fontSize(14).padding({ left: 12, right: 12 })
            .fontColor($r('app.color.ui_control')).backgroundColor($r('app.color.ui_accent'))
            .id('hdy-route-retest').enabled(!this.busy)
            .onClick((): void => {
              this.getUIContext().getFocusController().clearFocus();
              this.test();
            })
        }.width('100%')
      }
      if (this.busy) {
        LoadingProgress().color($r('app.color.ui_accent')).width(30).height(30).alignSelf(ItemAlign.Center)
          .id('hdy-route-wait')
      } else if (this.errorText) {
        Text(this.errorText).fontSize(14).fontColor($r('app.color.ui_error')).id('hdy-route-error')
      } else if (this.bypass) {
        this.field({ key: 'bypass', title: '分应用路由', value: '此应用绕过 VPN，由系统处理' })
      } else {
        this.details()
      }
    }
    .id('hdy-route-card').width('100%').padding({ left: 14, right: 14, top: 6, bottom: 17 })
    .alignItems(HorizontalAlign.Start).borderRadius(20)
    .backgroundColor(this.material ? Color.Transparent : $r('app.color.ui_container')).systemMaterial(this.material)
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -8 })))
  }
}
