import { uiMaterial } from '@kit.ArkUI';
import { NodeView } from '../profiles/NodeSession';
import { VpnProfile } from '../profiles/ProfileStore';
import { addressKinds, InfoReply, issueLabel, infoError, NodeAddress, NodeInfo, ServiceResult, serviceName, serviceReason, serviceResult,
  SITE_IDS, statusDelay, warningLabel } from '../profiles/NodeDiagnostics';
import { HdyNodeIcon } from './HdyNodeIcon';
import { nodeLabel } from './NodeRegion';
import { nodeMaterial } from './Material';
import { displaySize } from './HdyProfileCard';
import { HdySpeedTest } from './HdySpeedTest';
import { SpeedPlan } from '../profiles/SpeedPlan';

function place(address: NodeAddress): string {
  const values: string[] = [];
  for (const part of [address.country, address.region, address.city]) {
    if (part && !values.includes(part)) {
      values.push(part);
    }
  }
  return values.join(' · ');
}

function rateText(value: number): string {
  return value > 0 ? displaySize(value) + '/s' : value === -3 ? '排队中' :
    value === -2 ? '测速中' : value === -1 ? '失败' : '—';
}

@Component
export struct HdyNodeInfo {
  @Prop profile: VpnProfile;
  @Prop index: number;
  @Prop view: NodeView;
  @Prop @Watch('refresh') online: boolean;
  @Prop @Watch('visibleChanged') foreground: boolean;
  @Prop label: string;
  @Prop selectServices: boolean = false;
  @Prop secondary: boolean = false;
  @Prop isExit: boolean = true;
  request: (op: string, index: number, sites: string[]) => Promise<InfoReply> =
    (_op: string, _index: number, _sites: string[]): Promise<InfoReply> => Promise.resolve({ code: 19 } as InfoReply);
  action: (op: string, index: number, plan?: SpeedPlan) => void = (_op: string, _index: number): void => {};
  @State private speedMode: string = '';
  private speedIndex: number = -1;
  @State private info: NodeInfo | undefined = undefined;
  @State private errorText: string = '';
  @State private testing: boolean = false;
  @State private pending: boolean = false;
  @State private choosing: boolean = false;
  @State private selected: string[] = SITE_IDS.slice();
  private revision: number = 0;
  private timer: number = -1;
  private readonly surface: uiMaterial.Material | undefined = nodeMaterial();

  aboutToAppear(): void {
    this.refresh();
    this.choosing = this.selectServices && this.online;
  }

  aboutToDisappear(): void {
    this.revision++;
    clearTimeout(this.timer);
    if (this.testing) {
      this.request('inspectCancel', this.info?.index ?? this.index, []);
    }
  }

  private refresh(): void {
    this.info = undefined;
    this.testing = false;
    this.choosing = false;
    this.run('metadata');
  }

  private visibleChanged(): void {
    if (!this.foreground) {
      clearTimeout(this.timer);
    } else if (this.testing) {
      this.run('inspectStatus');
    }
  }

  private async run(op: string): Promise<void> {
    clearTimeout(this.timer);
    const token = ++this.revision;
    this.pending = true;
    this.errorText = '';
    if (this.index === -1 && !this.online) {
      this.errorText = '连接后可检测自动选择的实际出口';
      this.pending = false;
      return;
    }
    const index = op === 'inspectStatus' || op === 'inspectCancel' ? (this.info?.index ?? this.index) : this.index;
    const result = await this.request(op, index, op === 'services' ? this.selected : []);
    if (token !== this.revision) {
      return;
    }
    this.pending = false;
    this.testing = false;
    if (op === 'inspectCancel') {
      this.run('metadata');
      return;
    }
    if (result.code !== 0 || !result.meta) {
      this.errorText = infoError(result.code);
      return;
    }
    this.info = result.meta;
    this.testing = result.meta.running;
    if (this.testing && this.foreground) {
      this.timer = setTimeout((): void => { this.run('inspectStatus'); }, 650);
    }
  }

  private locate(): void {
    const source = this.profile.protectedConfig ? '' : '查询服务器归属时会通过该节点向 IPinfo 发送服务器公网 IP。';
    this.getUIContext().showAlertDialog({
      title: '检测真实出口？',
      message: '通过所选节点访问 IPQuery 和 Cloudflare。' + source,
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '检测', action: (): void => { this.run('locate'); } }
    });
  }

  private toggle(id: string): void {
    this.selected = this.selected.includes(id) ? this.selected.filter((s: string) => s !== id) :
      this.selected.concat(id);
  }

  private current(): number {
    return this.info?.index ?? this.index;
  }

  // Builder arguments are passed by value. Read live fields inside the
  // builder so a completed probe updates the open sheet in place.
  private value(server: boolean, key: string): string {
    if (!this.info) {
      return '';
    }
    const source = server ? this.info.server : this.info.exit;
    switch (key) {
      case 'ip': return source.ip;
      case 'region': return place(source);
      case 'org': return source.org;
      case 'asn': return source.asn;
      case 'type': return addressKinds(source);
      case 'risk': return source.risk === undefined ? '' : source.risk.toString() + ' / 100';
      case 'port': return this.info.port > 0 ? this.info.port.toString() : '';
      default: return '';
    }
  }

  @Builder
  field(title: string, server: boolean, key: string) {
    if (this.value(server, key)) {
      Row({ space: 14 }) {
        Text(title).fontSize(14).fontColor($r('app.color.ui_secondary'))
        Text(this.value(server, key)).fontSize(14).fontWeight(FontWeight.Medium).textAlign(TextAlign.End)
          .fontColor($r('app.color.ui_text')).copyOption(CopyOptions.LocalDevice)
          .wordBreak(WordBreak.BREAK_ALL).layoutWeight(1).id((server ? 'hdy-server-' : 'hdy-exit-') + key)
      }
      .width('100%').constraintSize({ minHeight: 34 })
    }
  }

  @Builder
  address(server: boolean) {
    if (this.value(server, 'ip') || this.value(server, 'region') || this.value(server, 'org') ||
      (server && !!this.info?.port)) {
      Column({ space: 2 }) {
        Text(server ? '服务器' : '实际出口').fontSize(15).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.ui_accent')).margin({ bottom: 4 })
        this.field('IP', server, 'ip')
        if (server) {
          this.field('端口', server, 'port')
        }
        this.field('地区', server, 'region')
        this.field('机构', server, 'org')
        this.field('ASN', server, 'asn')
        if (!server) {
          this.field('网络类型', false, 'type')
          this.field('IPQuery 风险分', false, 'risk')
        }
      }
      .alignItems(HorizontalAlign.Start).width('100%').padding(14).borderRadius(16)
      .backgroundColor($r('app.color.ui_surface')).transition(TransitionEffect.OPACITY)
    }
  }

  @Builder
  metric(title: string, op: string) {
    Column({ space: 6 }) {
      Text(title).fontSize(13).fontColor($r('app.color.ui_secondary'))
      Text(op === 'ping' ? statusDelay(this.view.values.delays[this.current()] ?? 0) :
        rateText((op === 'download' ? this.view.values.downloads : this.view.values.uploads)[this.current()] ?? 0))
        .fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_accent'))
        .maxLines(1).minFontSize(11).maxFontSize(15)
    }
    .layoutWeight(1).padding({ top: 14, bottom: 14 }).borderRadius(16)
    .backgroundColor(this.surface ? Color.Transparent : $r('app.color.ui_container')).systemMaterial(this.surface)
    .enabled((!this.secondary || this.online) && !this.view.testing && this.current() >= 0)
    .id('hdy-info-' + op)
    .onClick((): void => {
      if (op === 'ping') {
        this.action('test', this.current());
      } else {
        this.speedIndex = this.current();
        this.speedMode = op;
      }
    })
  }

  @Builder
  sites() {
    Row({ space: 10 }) {
      Button('返回').fontSize(15).fontColor($r('app.color.ui_accent')).backgroundColor(Color.Transparent)
        .onClick((): void => { this.choosing = false; })
      Blank()
      Button(this.selected.length === SITE_IDS.length ? '清空' : '全选').height(44)
        .id('hdy-sites-all').fontColor($r('app.color.ui_accent')).backgroundColor(Color.Transparent)
        .onClick((): void => { this.selected = this.selected.length === SITE_IDS.length ? [] : SITE_IDS.slice(); })
    }.width('100%')
    Scroll() {
      Column() {
        ForEach(SITE_IDS, (id: string, i: number) => {
          if (i === 0 || i === 9 || i === 14 || i === 16) {
            Text(i === 0 ? 'AI' : (i === 9 ? '流媒体' : (i === 14 ? '社交' : 'IP 信誉')))
              .fontColor($r('app.color.ui_secondary')).fontSize(14).padding({ top: 12, bottom: 6 })
          }
          Row({ space: 12 }) {
            Text(serviceName(id)).fontSize(16).fontColor($r('app.color.ui_text')).layoutWeight(1)
            Checkbox().select(this.selected.includes(id)).selectedColor($r('app.color.ui_accent'))
              .hitTestBehavior(HitTestMode.None)
          }
          .width('100%').constraintSize({ minHeight: 46 }).id('hdy-site-' + i)
          .accessibilityGroup(true).accessibilitySelected(this.selected.includes(id))
          .onClick((): void => this.toggle(id))
        }, (id: string): string => id)
      }.alignItems(HorizontalAlign.Start).padding({ left: 14, right: 8 })
    }.width('100%').layoutWeight(1).scrollBar(BarState.Off)
    Text('通过此节点访问所选服务，部分检测会查询 IPQuery 或 Cloudflare。')
      .fontSize(13).fontColor($r('app.color.ui_secondary')).width('100%')
    Button('通过节点检测 · ' + this.selected.length).width('100%').height(48).id('hdy-sites-start')
      .enabled(this.online && this.selected.length > 0 && !this.pending)
      .fontColor($r('app.color.ui_control')).backgroundColor($r('app.color.ui_accent'))
      .onClick((): void => {
        this.choosing = false;
        this.run('services');
      })
  }

  @Builder
  report() {
    if (this.info?.services?.length) {
      Column() {
        ForEach(this.info.services, (item: ServiceResult) => {
          Row({ space: 12 }) {
            Text(serviceName(item.id)).fontColor($r('app.color.ui_text')).fontSize(15).layoutWeight(1)
            Column({ space: 3 }) {
              Text(serviceResult(item)).fontSize(14)
                .fontColor(item.status === 1 ? $r('app.color.ui_accent') :
                  (item.status === 3 || item.status === 5 ? $r('app.color.ui_error') : $r('app.color.ui_text')))
              if (item.reason) {
                Text(serviceReason(item)).fontSize(13).fontColor($r('app.color.ui_text')).textAlign(TextAlign.End)
              }
              if (item.detail) {
                Text(item.detail).fontSize(12).fontColor($r('app.color.ui_secondary'))
              }
            }.alignItems(HorizontalAlign.End).constraintSize({ maxWidth: '60%' })
          }
          .width('100%').constraintSize({ minHeight: 48 }).id('hdy-service-result-' + item.status)
        }, (item: ServiceResult): string => item.id + item.status + item.detail + item.region + (item.reason ?? ''))
      }.width('100%').padding(12).borderRadius(16).backgroundColor($r('app.color.ui_surface'))
    }
  }

  @Builder
  facts() {
    Scroll() {
      Column({ space: 12 }) {
        Row({ space: 14 }) {
          HdyNodeIcon({ label: this.profile.nodes[this.current()] ?? '', diameter: 48,
            server: this.info?.server.country ?? '', exit: this.info?.exit.country ?? '',
            automatic: this.current() < 0 })
          Column({ space: 5 }) {
            Text(nodeLabel(this.profile.nodes[this.current()] ?? this.label))
              .fontSize(19).fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_text'))
              .maxLines(3).textOverflow({ overflow: TextOverflow.Ellipsis })
            Text((this.index === -1 ? this.label + ' · ' : '') + (this.info?.protocol ?? '').toUpperCase())
              .fontSize(14).fontColor($r('app.color.ui_secondary')).id('hdy-node-protocol')
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        }.width('100%')
        if (this.errorText || this.info?.failure || this.view.values.delays[this.current()] === -1) {
          Text(this.errorText || issueLabel(this.info?.failure ?? '') || '延迟测试无响应')
            .fontSize(14).fontColor($r('app.color.ui_error')).id('hdy-info-error')
        }
        if (this.info?.warning === 'insecure') {
          Text(warningLabel(this.info?.reason || 'insecure') + '，请确认服务器可信。').fontColor($r('app.color.ui_error')).fontSize(14)
        }
        if (this.info?.upgrade) {
          Text('REALITY 服务器需要升级' + (this.info.removeAt > 0 ?
            '，旧密钥交换方式将于 ' + new Date(this.info.removeAt).toLocaleDateString() + ' 停用。' : '。'))
            .fontColor($r('app.color.ui_error')).fontSize(14)
        }
        Row({ space: 8 }) {
          this.metric('延迟', 'ping')
          this.metric('下载', 'download')
          this.metric('上传', 'upload')
        }.width('100%')
        if (this.info) {
          this.address(true)
          this.address(false)
        }
        this.report()
      }.width('100%').alignItems(HorizontalAlign.Start)
    }.layoutWeight(1).scrollBar(BarState.Off).width('100%').align(Alignment.Top)
    if (this.testing || this.pending) {
      Row({ space: 14 }) {
        LoadingProgress().color($r('app.color.ui_accent')).width(25).height(25)
        if (this.testing) {
          Button('停止检测').height(44).id('hdy-info-cancel')
            .fontColor($r('app.color.ui_accent')).backgroundColor(Color.Transparent)
            .onClick((): void => { this.run('inspectCancel'); })
        }
      }.height(48)
    } else if (this.secondary && !this.isExit) {
      Text('前置节点只测延迟与带宽，出口检测请选主节点').fontSize(14).fontColor($r('app.color.ui_secondary'))
    } else if (this.online) {
      Row({ space: 10 }) {
        Button('服务可用性').id('hdy-info-services').height(48).layoutWeight(1)
          .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_container'))
          .onClick((): void => { this.choosing = true; })
        Button('检测出口').id('hdy-info-locate').height(48).layoutWeight(1)
          .fontColor($r('app.color.ui_control')).backgroundColor($r('app.color.ui_accent'))
          .onClick((): void => this.locate())
      }.width('100%')
    } else if (this.index >= 0) {
      Text('连接 VPN 后可检测出口和服务可用性').fontSize(14).fontColor($r('app.color.ui_secondary'))
    }
  }

  build() {
    Column({ space: 12 }) {
      if (this.speedMode && this.speedIndex >= 0) {
        HdySpeedTest({ index: this.speedIndex, count: this.profile.nodes.length, startDirection: this.speedMode,
          busy: this.view.testing, onClose: (): void => { this.speedMode = ''; },
          onRun: (plan: SpeedPlan): void => {
            this.action('speed', this.speedIndex, plan);
            this.speedMode = '';
          },
          onClear: (): void => { this.action('clearSpeed', -1); } })
      } else if (this.choosing) {
        this.sites()
      } else {
        this.facts()
      }
    }
    .width('100%').height('100%')
    .animation({ duration: 200, curve: Curve.EaseOut })
  }
}
