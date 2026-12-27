import { uiMaterial } from '@kit.ArkUI';
import {
  chainLabel, connectionProgram, connectionTime, ConnectionFeed, ConnectionItem, FeedState, idleFeed
} from './ConnectionFeed';
import { displaySize } from './HdyProfileCard';
import { nodeMaterial } from './Material';
import { HdySetting } from '../settings/SettingsWidgets';
import { routeTarget, searchFilter } from '../vpn/RouteProbe';
import { HdyRouteTest, RoutePlan } from './HdyRouteTest';

interface OwnerSample {
  checked: number;
  named: number;
  uidOnly: number;
  denied: number;
}

interface OwnerCheck {
  code: number;
  samples?: OwnerSample[];
}

function coverageText(check: OwnerCheck): string {
  if (check.code === 23) {
    return '请稍后再试';
  }
  if (check.code !== 0 || !check.samples || check.samples.length !== 4) {
    return '未能查询来源，请确认 VPN 已连接';
  }
  const names: string[] = ['IPv4 TCP', 'IPv4 UDP', 'IPv6 TCP', 'IPv6 UDP'];
  const details: string[] = [];
  let i = 0;
  for (const item of check.samples) {
    const title = names[i++];
    if (item.checked > 0) {
      let text = title + '　已识别 ' + item.named + '/' + item.checked;
      if (item.uidOnly) {
        text += '，仅 UID ' + item.uidOnly;
      }
      if (item.denied) {
        text += '，查询失败 ' + item.denied;
      }
      details.push(text);
    }
  }
  return details.length ? details.join('\n') + '\n\n结果只反映当前连接，不能用于判断首包路由。' :
    '没有可检查的 VPN 连接。请让其他应用产生流量后重试。';
}

// Keep the same component and touch target while byte counts are changing.
// A newly arrived flow must never inherit another flow's expanded state.
@Observed
class LiveConnection {
  item: ConnectionItem;
  path: string;

  constructor(item: ConnectionItem, path: string) {
    this.item = item;
    this.path = path;
  }
}

// A single object literal lets ArkUI observe the field expression in the
// builder. Positional strings would retain the first sample for this UUID.
interface ConnectionField {
  label: string;
  value: string;
}

interface ConnectionMetric {
  id: string;
  value: string;
}

@Component
struct HdyConnectionRow {
  @ObjectLink flow: LiveConnection;
  @Prop closing: string;
  onClose: (id: string) => void = (_id: string): void => {};
  @State private expanded: boolean = false;

  private title(): string {
    return this.flow.item.host || this.flow.item.destination || '未知目标';
  }

  private description(): string {
    const item = this.flow.item;
    const protocol = [item.network, item.protocol].filter((part: string) => !!part).join('/').toUpperCase();
    return [protocol, item.host ? item.destination : '']
      .filter((part: string) => !!part).join('  ·  ');
  }

  private toggle(): void {
    this.getUIContext().animateTo({ duration: 210, curve: Curve.EaseOut }, (): void => {
      this.expanded = !this.expanded;
    });
  }

  @Builder
  field($$: ConnectionField) {
    if ($$.value) {
      Row({ space: 10 }) {
        Text($$.label)
          .fontSize(13).width(66).maxFontScale(1.25)
          .fontColor($r('app.color.ui_secondary'))
        Text($$.value)
          .fontSize(14).layoutWeight(1)
          .fontColor($r('app.color.ui_text'))
          .wordBreak(WordBreak.BREAK_ALL)
          .copyOption(CopyOptions.InApp)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
    }
  }

  @Builder
  details() {
    Column({ space: 10 }) {
      this.field({ label: '域名', value: this.flow.item.host })
      this.field({ label: '目标', value: this.flow.item.destination })
      if (this.flow.item.original && this.flow.item.original !== this.flow.item.destination) {
        this.field({ label: '原始目标', value: this.flow.item.original ?? '' })
      }
      this.field({ label: '来源', value: this.flow.item.source })
      this.field({ label: '应用', value: connectionProgram(this.flow.item.process) })
      this.field({ label: '入站', value: this.flow.item.inboundType || this.flow.item.inbound })
      this.field({ label: '出站链', value: this.flow.path })
      this.field({ label: '规则', value: this.flow.item.rule || '默认出站' })
      this.field({ label: '建立时间', value: connectionTime(this.flow.item.startedAt) })
      this.field({ label: '上传', value: displaySize(this.flow.item.upload) })
      this.field({ label: '下载', value: displaySize(this.flow.item.download) })
    }
    .id('hdy-connection-details')
    .padding({ top: 6, bottom: 16, left: 14, right: 14 })
    .width('100%')
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -6 })))
  }

  @Builder
  metric($$: ConnectionMetric) {
    Text($$.value)
      .id($$.id)
      .fontColor($r('app.color.ui_secondary'))
      .fontSize(12).maxFontScale(1.2)
      .minFontSize(10).maxFontSize(12)
      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
  }

  build() {
    Column() {
      Row() {
        Row({ space: 9 }) {
          SymbolGlyph(this.flow.item.network === 'udp' ? $r('sys.symbol.wifi') :
            $r('sys.symbol.arrow_left_arrow_right'))
            .fontSize('20vp').fontColor([$r('app.color.ui_secondary')])
            .accessibilityLevel('no')
          Column({ space: 4 }) {
            Text(this.title())
              .fontSize(16).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.ui_text'))
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              .ellipsisMode(EllipsisMode.CENTER)
            Text(this.description())
              .fontSize(12).fontColor($r('app.color.ui_secondary'))
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.flow.item.process) {
              Text(connectionProgram(this.flow.item.process)).id('hdy-connection-process')
                .fontSize(12).fontColor($r('app.color.ui_secondary'))
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            if (this.flow.path) {
              Text(this.flow.path)
                .fontSize(12).fontColor($r('app.color.ui_accent'))
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                .ellipsisMode(EllipsisMode.START)
            }
            Text(this.flow.item.rule || '默认出站')
              .fontSize(12).fontColor($r('app.color.ui_secondary'))
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Column({ space: 5 }) {
            this.metric({ id: 'hdy-connection-upload-speed', value: '↑ ' + displaySize(this.flow.item.uploadSpeed) + '/s' })
            this.metric({ id: 'hdy-connection-download-speed',
              value: '↓ ' + displaySize(this.flow.item.downloadSpeed) + '/s' })
            this.metric({ id: 'hdy-connection-traffic',
              value: displaySize(this.flow.item.upload) + ' / ' + displaySize(this.flow.item.download) })
          }
          .alignItems(HorizontalAlign.End)
          .constraintSize({ maxWidth: '37%' })
        }
        .id('hdy-connection-row')
        .layoutWeight(1)
        .padding({ top: 13, bottom: 13, left: 10 })
        .accessibilityGroup(true)
        .accessibilityDescription(this.expanded ? '收起连接详情' : '展开连接详情')
        .onClick((): void => this.toggle())
        Button({ type: ButtonType.Circle }) {
          if (this.closing === this.flow.item.id) {
            LoadingProgress().width(17).height(17).color($r('app.color.ui_accent'))
          } else {
            SymbolGlyph($r('sys.symbol.xmark')).fontSize('16vp').fontColor([$r('app.color.ui_secondary')])
          }
        }
        .id('hdy-connection-close')
        .accessibilityText('关闭连接 ' + this.title())
        .width(44).height(44)
        .backgroundColor(Color.Transparent)
        .enabled(!this.closing)
        .onClick((): void => this.onClose(this.flow.item.id))
      }
      .width('100%')
      if (this.expanded) {
        this.details()
      }
    }
    .width('100%')
    .borderRadius(18)
    .backgroundColor(this.expanded ? $r('app.color.ui_container') : Color.Transparent)
  }
}

@Component
export struct HdyConnections {
  @Prop @Watch('resume') connected: boolean;
  @Prop @Watch('resume') foreground: boolean;
  @Prop names: string[];
  @Prop chainNode: string = '';
  @Prop appMode: string = 'all';
  @Prop apps: string[] = [];
  @Prop self: string = '';
  @State private input: string = '';
  @State private checkingOwners: boolean = false;
  private ownerRevision: number = 0;
  @State private route: RoutePlan | undefined = undefined;
  private queryNumber: number = 0;
  private readonly scroller: Scroller = new Scroller();
  @StorageLink('hdyConnectionOwners') private owners: boolean = false;
  request: (raw: string) => Promise<string> = (_raw: string): Promise<string> => Promise.resolve('');
  onBack: () => void = (): void => {};
  @State private state: FeedState = idleFeed();
  @State private rows: LiveConnection[] = [];
  private live: Map<string, LiveConnection> = new Map<string, LiveConnection>();
  private mounted: boolean = false;
  private readonly material: uiMaterial.Material | undefined = nodeMaterial();
  private readonly feed: ConnectionFeed = new ConnectionFeed((raw: string) => this.request(raw),
    (state: FeedState): void => this.apply(state), (): void => this.reportFailure());

  aboutToAppear(): void {
    this.mounted = true;
    this.feed.setOwners(this.owners);
    this.resume();
  }

  aboutToDisappear(): void {
    this.mounted = false;
    this.feed.setActive(false);
    this.live.clear();
  }

  private resume(): void {
    if (!this.connected || !this.foreground) {
      this.ownerRevision++;
      this.route = undefined;
    }
    this.feed.setActive(this.mounted && this.foreground && this.connected);
  }

  private async checkOwners(): Promise<void> {
    if (!this.connected || !this.foreground || !this.owners || this.checkingOwners) {
      return;
    }
    const revision = ++this.ownerRevision;
    this.checkingOwners = true;
    let message: string;
    try {
      const raw = await this.request('{"op":"ownerProbe"}');
      message = coverageText(JSON.parse(raw) as OwnerCheck);
    } catch {
      message = '查询失败，请稍后再试';
    } finally {
      this.checkingOwners = false;
    }
    if (this.mounted && this.connected && this.foreground && this.owners && revision === this.ownerRevision) {
      this.getUIContext().showAlertDialog({ title: '来源应用识别', message: message,
        confirm: { value: '知道了', action: (): void => {} } });
    }
  }

  private probe(): void {
    if (!this.connected || !this.foreground || !this.input.trim()) {
      return;
    }
    this.getUIContext().getFocusController().clearFocus();
    this.scroller.scrollEdge(Edge.Top);
    this.getUIContext().animateTo({ duration: 210, curve: Curve.EaseOut }, (): void => {
      this.route = { target: routeTarget(this.input), number: ++this.queryNumber };
    });
  }

  private apply(state: FeedState): void {
    if (!this.mounted) {
      return;
    }
    const next = new Map<string, LiveConnection>();
    const rows: LiveConnection[] = [];
    if (state.page) {
      for (const item of state.page.items) {
        const path = chainLabel(item.chain, this.names, this.chainNode);
        let flow = this.live.get(item.id);
        if (flow) {
          flow.item = item;
          flow.path = path;
        } else {
          flow = new LiveConnection(item, path);
        }
        next.set(item.id, flow);
        rows.push(flow);
      }
    }
    this.live = next;
    this.rows = rows;
    this.state = state;
  }

  private reportFailure(): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: '未能关闭连接，请重试' });
    } catch {
      // The window may have closed before the response arrived.
    }
  }

  private confirmAll(): void {
    const accept = this.feed.closeAllAction();
    this.getUIContext().showAlertDialog({
      title: '关闭全部连接？',
      message: this.state.query ? '未显示的连接也会关闭。VPN 将保持连接。' :
        '正在进行的下载或通话可能中断。VPN 将保持连接。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '全部关闭', fontColor: $r('app.color.ui_error'), action: accept }
    });
  }

  private message(): string {
    if (!this.connected) {
      return 'VPN 未连接';
    }
    if (this.state.status === 'error') {
      return '无法读取活动连接';
    }
    return this.state.query ? '没有匹配的连接' : '暂无活动连接';
  }

  @Builder
  header() {
    Row({ space: 8 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.arrow_left')).fontSize('21vp').fontColor([$r('app.color.ui_text')])
      }
      .width(44).height(44).backgroundColor(Color.Transparent)
      .id('hdy-connections-back').accessibilityText('返回')
      .onClick((): void => this.onBack())
      Text('活动连接')
        .fontSize(22).minFontSize(16).maxFontSize(22).maxLines(1)
        .fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_text')).layoutWeight(1)
      if (this.state.page && this.state.page.total > 0) {
        Button(this.state.closing === 'all' ? '关闭中…' : '全部关闭')
          .height(44).padding({ left: 14, right: 14 }).fontSize(14)
          .fontColor($r('app.color.ui_error'))
          .backgroundColor(this.material ? Color.Transparent : $r('app.color.ui_surface'))
          .systemMaterial(this.material)
          .id('hdy-connections-close-all')
          .enabled(!this.state.closing)
          .onClick((): void => this.confirmAll())
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 64 })
    .padding({ left: 10, right: 16 })
  }

  @Builder
  summary() {
    if (this.state.page) {
      Flex({ alignItems: ItemAlign.Center, justifyContent: FlexAlign.SpaceBetween, wrap: FlexWrap.Wrap }) {
        Text(this.state.page.matched + ' 条连接')
          .id('hdy-connections-summary')
          .fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_text'))
        Text('↑ ' + displaySize(this.state.page.uploadTotal) + '   ↓ ' + displaySize(this.state.page.downloadTotal))
          .fontSize(13).fontColor($r('app.color.ui_secondary'))
      }
      .width('100%')
      .padding({ top: 14, bottom: 9, left: 20, right: 20 })
    }
  }

  @Builder
  empty() {
    Column({ space: 12 }) {
      if (this.state.status === 'loading') {
        LoadingProgress().width(36).height(36).color($r('app.color.ui_accent'))
      } else {
        SymbolGlyph(this.connected ? $r('sys.symbol.link') : $r('sys.symbol.wifi_slash'))
          .fontSize('36vp').fontColor([$r('app.color.ui_secondary')])
        Text(this.message()).id('hdy-connections-empty')
          .fontSize(15).textAlign(TextAlign.Center).fontColor($r('app.color.ui_secondary'))
        if (this.state.status === 'error') {
          Button('重试').height(44).fontSize(15).padding({ left: 24, right: 24 })
            .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_container'))
            .id('hdy-connections-retry').onClick((): void => this.feed.move(0))
        }
      }
    }
    .constraintSize({ minHeight: 206 })
    .justifyContent(FlexAlign.Center)
    .width('100%')
    .padding({ bottom: 42 })
  }

  @Builder
  pager() {
    if (this.state.page && this.state.page.matched > this.rows.length) {
      Row() {
        Button('上一页').height(44).fontSize(14).fontColor($r('app.color.ui_accent'))
          .id('hdy-connections-prev').backgroundColor(Color.Transparent)
          .enabled(!this.state.closing && this.state.offset > 0)
          .onClick((): void => this.feed.move(-1))
        Text((this.state.offset + 1) + '–' + (this.state.offset + this.rows.length) + ' / ' + this.state.page.matched)
          .fontSize(13).fontColor($r('app.color.ui_secondary'))
        Button('下一页').height(44).fontSize(14).fontColor($r('app.color.ui_accent'))
          .id('hdy-connections-next').backgroundColor(Color.Transparent)
          .enabled(!this.state.closing && this.state.offset + this.rows.length < this.state.page.matched)
          .onClick((): void => this.feed.move(1))
      }
      .width('100%').justifyContent(FlexAlign.SpaceBetween)
      .padding({ left: 12, right: 12, bottom: 4 })
    }
  }

  @Builder
  searchBar() {
    Row({ space: 8 }) {
      Search({ placeholder: this.owners ? '搜索应用、网站、节点或规则' : '搜索网站、地址、节点或规则' })
        .height(46).layoutWeight(1).maxLength(4096)
        .backgroundColor($r('app.color.ui_surface'))
        .id('hdy-connections-search')
        .enabled(this.connected)
        .onChange((text: string): void => {
          this.input = text;
          this.feed.search(searchFilter(text));
        })
        .onSubmit((): void => this.probe())
      if (this.connected && this.input.trim()) {
        Button('路由试算').height(44).padding({ left: 14, right: 14 }).fontSize(14)
          .fontColor($r('app.color.ui_accent')).id('hdy-route-test')
          .backgroundColor(this.material ? Color.Transparent : $r('app.color.ui_surface'))
          .systemMaterial(this.material).onClick((): void => this.probe())
          .transition(TransitionEffect.OPACITY)
      }
    }.width('100%').padding({ left: 16, right: 16, bottom: 6 })
  }

  build() {
    Column() {
      this.header()
      this.searchBar()
      List({ scroller: this.scroller }) {
        if (this.route && this.connected) {
          ListItem() {
            HdyRouteTest({
              plan: this.route, names: this.names, chainNode: this.chainNode, apps: this.apps,
              appMode: this.appMode, self: this.self, request: this.request,
              dismiss: (): void => {
                this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut }, (): void => {
                  this.route = undefined;
                });
              }
            })
          }.padding({ left: 6, right: 6, bottom: 9, top: 6 })
        }
        ListItem() {
          HdySetting({ icon: $r('sys.symbol.square_grid_2x2'), label: '显示应用',
            summary: '查询每条连接的来源，部分应用可能只显示 UID',
            switchRow: true, checked: this.owners, onSwitch: (enabled: boolean): void => {
              this.ownerRevision++;
              this.owners = enabled;
              this.feed.setOwners(enabled);
            } })
            .id('hdy-connections-owners')
            .padding({ left: 7, right: 7, top: 4 })
            .enabled(!this.state.closing && this.connected)
        }
        if (this.owners && this.connected) {
          ListItem() {
            HdySetting({ icon: $r('sys.symbol.lock_shield'), label: this.checkingOwners ? '正在检测' : '检测应用识别率',
              onOpen: (): void => { this.checkOwners(); } })
              .id('hdy-check-owners').padding({ left: 7, right: 7 })
              .enabled(!this.checkingOwners && !this.state.closing)
          }
        }
        if (this.state.page) {
          ListItem() {
            this.summary()
          }
        }
        ForEach(this.rows, (flow: LiveConnection) => {
          ListItem() {
            HdyConnectionRow({ flow: flow, closing: this.state.closing,
              onClose: (id: string): void => { this.feed.close(id); } })
          }
        }, (flow: LiveConnection): string => flow.item.id)
        if (!this.rows.length && (!this.route || this.state.status === 'error')) {
          ListItem() {
            this.empty()
          }
        }
      }
      .id('hdy-connections-list')
      .divider({ strokeWidth: 0.5, startMargin: 39, endMargin: 14, color: $r('app.color.ui_divider') })
      .width('100%')
      .padding({ left: 9, right: 9 })
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      this.pager()
    }
    .width('100%').height('100%')
    .constraintSize({ maxWidth: 960 })
    .radialGradient({ center: ['50%', '0%'], radius: '75%',
      colors: [[$r('app.color.ui_sky'), 0], ['#00FFFFFF', 1]] })
  }
}
