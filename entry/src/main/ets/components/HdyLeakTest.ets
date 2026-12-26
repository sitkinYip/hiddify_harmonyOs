import { uiMaterial } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { i18n } from '@kit.LocalizationKit';
import core from 'libhiddify.so';
import { CheckAddress, CheckCard, CheckRow, CheckReply, CheckReport, LEVELS, SUGGESTIONS, SUGGESTION_NOTES,
  networkCards, leakCards, overallLevel } from '../profiles/NetworkChecks';
import { copyProfileText } from '../profiles/ProfileOutput';
import { AppSettings } from '../settings/SettingsStore';
import { nodeMaterial } from './Material';

const BROWSER_PAGES: string[] = [
  'https://ipleak.net/', 'https://coveryourtracks.eff.org/', 'https://mullvad.net/browser',
  'https://www.torproject.org/download/', 'https://librewolf.net/', 'https://brave.com/download/'
];

@Component
export struct HdyLeakTest {
  @Prop @Watch('modeChanged') online: boolean;
  @Prop @Watch('modeChanged') idle: boolean;
  @Prop @Watch('visibilityChanged') foreground: boolean;
  @Prop @Watch('modeChanged') changing: boolean;
  @Prop @Watch('modeChanged') networkPage: boolean;
  @Prop config: AppSettings;
  onBack: () => void = (): void => {};
  onNetwork: () => void = (): void => {};
  onServices: () => void = (): void => {};
  onError: (message: string) => void = (_message: string): void => {};
  request: (raw: string) => Promise<string> = (_raw: string): Promise<string> => Promise.resolve('');
  @State private running: boolean = false;
  @State private completed: boolean = false;
  @State private title: string = '';
  @State private note: string = '';
  @State private level: number = 1;
  @State private count: number = 0;
  @State private cards: CheckCard[] = [];
  @State private open: string[] = [];
  @State private magnet: string = '';
  @State private torrentNote: string = '';
  private epoch: number = 0;
  private timer: number = -1;
  private real?: CheckAddress;
  private real6?: CheckAddress;
  private directDone: boolean = false;
  private missedReplies: number = 0;
  private report?: CheckReport;
  private region: string = '';
  private zone: string = '';
  private languages: string = '';
  private mounted: boolean = false;
  private readonly surface: uiMaterial.Material | undefined = nodeMaterial();

  aboutToAppear(): void {
    this.mounted = true;
    try {
      this.region = i18n.System.getSystemRegion().toUpperCase();
      this.zone = i18n.getTimeZone().getID();
      this.languages = i18n.System.getPreferredLanguageList().join('、');
    } catch {
      // System locale details may be unavailable.
    }
  }

  private async openPage(index: number): Promise<void> {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await context.openLink(BROWSER_PAGES[index]);
    } catch {
      this.onError('无法打开浏览器');
    }
  }

  private zoneNote(): string {
    const zones: string[] = [];
    for (const address of [this.report?.v4, this.report?.v6, this.report?.fallback]) {
      if (address?.zone && !zones.includes(address.zone)) {
        zones.push(address.zone);
      }
    }
    if (!this.zone || !zones.length || zones.includes(this.zone)) {
      return '';
    }
    return '出口时区为 ' + zones.join('、') + '，与设备时区不同';
  }

  aboutToDisappear(): void {
    this.mounted = false;
    this.stop();
  }

  private visibilityChanged(): void {
    if (!this.foreground && this.running) {
      this.modeChanged();
    } else if (this.magnet) {
      clearTimeout(this.timer);
      if (this.foreground && this.online) {
        this.pollTorrent(++this.epoch, true);
      } else {
        this.epoch++;
        this.local('checkCancel');
      }
    }
  }

  private modeChanged(): void {
    this.stop();
    this.completed = false;
    this.report = undefined;
    this.real = undefined;
    this.real6 = undefined;
    this.missedReplies = 0;
    this.cards = [];
    this.open = [];
    this.title = '';
    this.note = '';
    this.level = 1;
    this.count = 0;
  }

  private stop(): void {
    this.epoch++;
    clearTimeout(this.timer);
    if (this.running || this.magnet) {
      this.local('checkCancel');
      if (this.online && this.running && !this.directDone) {
        this.direct('directCancel');
      }
    }
    this.running = false;
    this.magnet = '';
    this.torrentNote = '';
  }

  private async direct(op: string): Promise<CheckReport | undefined> {
    try {
      const result = JSON.parse(await this.request(JSON.stringify({ op: op }))) as CheckReply;
      if (!result.code && result.direct) {
        return JSON.parse(result.direct) as CheckReport;
      }
    } catch {
      // Only a confirmed response is usable as a baseline.
    }
    return undefined;
  }

  private async local(op: string): Promise<CheckReport | undefined> {
    try {
      const task: Promise<string> = core.command(JSON.stringify({
        op: op, target: this.config.dns, id: this.magnet
      }));
      const reply = JSON.parse(await task) as CheckReply;
      return reply.code === 0 ? reply.check : undefined;
    } catch {
      return undefined;
    }
  }

  private async baseline(token: number, start: boolean): Promise<void> {
    const result = await this.direct(start ? 'directStart' : 'directStatus');
    if (token !== this.epoch) {
      return;
    }
    if (!result) {
      // A late start reply doesn't mean the extension failed to start.
      this.directDone = ++this.missedReplies >= 3;
      return;
    }
    this.missedReplies = 0;
    if (result.done) {
      this.directDone = true;
      this.real = result.v4;
      this.real6 = result.v6;
    }
  }

  private results(output: CheckReport, peers: CheckAddress[] = []): CheckCard[] {
    const pending = !this.directDone ? '查询中' : (this.missedReplies ? 'VPN 扩展未响应' : '未取得对照地址');
    return leakCards(output, this.real, this.config, this.region, peers, pending, this.real6);
  }

  private async poll(token: number, start: boolean): Promise<void> {
    const operation = start ? (this.networkPage ? 'networkCheck' : 'leakCheck') : 'checkStatus';
    const baseline = this.directDone ? Promise.resolve() : this.baseline(token, start);
    const output = await this.local(operation);
    await baseline;
    if (token !== this.epoch || !this.mounted) {
      return;
    }
    if (!output) {
      this.stop();
      this.title = '检测中断';
      this.note = '请检查网络后重试';
      return;
    }
    this.count = output.progress;
    if (this.networkPage) {
      this.cards = networkCards(output);
    } else if (output.progress > 0) {
      this.cards = this.results(output);
    }
    if (!output.done || !this.directDone) {
      this.timer = setTimeout((): void => { this.poll(token, false); }, 450);
      return;
    }
    this.report = output;
    this.running = false;
    this.completed = true;
    this.local('checkCancel');
    if (this.online) {
      this.direct('directCancel');
    }
    if (this.networkPage) {
      this.level = output.suggestion === 1 ? 0 : (output.suggestion === 6 ? 3 : 2);
      this.title = SUGGESTIONS[output.suggestion] ?? '无法判断';
      this.note = SUGGESTION_NOTES[output.suggestion] ?? '';
    } else {
      this.level = overallLevel(this.cards);
      this.title = LEVELS[this.level];
      this.note = this.cards.some((c: CheckCard) => c.id === 'route' && c.level === 2) ?
        '直连规则会让匹配的流量绕过代理。' : '';
    }
    if (output.error) {
      this.level = Math.max(this.level, 1);
      this.title = this.level === 3 && !this.networkPage ? LEVELS[3] : '检测未完成';
      this.note = '部分请求没有及时返回';
    }
    this.open = this.cards.filter((card: CheckCard) => card.level > 0).slice(0, 1)
      .map((card: CheckCard) => card.id);
  }

  private begin(): void {
    if (!this.mounted || !this.foreground || (this.networkPage ? !this.idle : !this.online || this.changing)) {
      return;
    }
    this.modeChanged();
    this.directDone = this.networkPage;
    this.running = true;
    this.poll(++this.epoch, true);
  }

  private check(): void {
    if (this.running) {
      this.modeChanged();
      return;
    }
    if (this.networkPage) {
      this.begin();
      return;
    }
    this.getUIContext().showAlertDialog({
      title: '对比直连与代理出口？',
      message: '直连 ip.sb 查询 IPv4 和 IPv6，失败时尝试 Cloudflare 及 Google、Cloudflare 的 STUN 服务。VPN 内会访问 ipleak.net、bash.ws、ip.sb、Cloudflare 和上述 STUN 服务。结果仅在本页显示。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '开始检查', action: (): void => this.begin() }
    });
  }

  private async pollTorrent(token: number, start: boolean): Promise<void> {
    const value = await this.local(start ? 'torrentCheck' : 'checkStatus');
    if (!this.mounted || !this.magnet || token !== this.epoch) {
      return;
    }
    const done = !value || value.done;
    if (done && this.report) {
      if (value?.peers?.length) {
        this.cards = this.results(this.report, value.peers);
        this.level = overallLevel(this.cards);
        this.title = LEVELS[this.level];
        this.torrentNote = '收到 ' + value.peers.length + ' 个地址';
      } else {
        this.torrentNote = !value || value.error ? '查询失败，10 秒后重试' : '等待客户端上报';
      }
    }
    this.timer = setTimeout((): void => { this.pollTorrent(token, done); }, done ? 10000 : 600);
  }

  private async torrent(): Promise<void> {
    if (this.magnet) {
      this.stop();
      return;
    }
    const token = ++this.epoch;
    const hash = (util.generateRandomUUID() + util.generateRandomUUID()).replace(/-/g, '').slice(0, 40).toLowerCase();
    try {
      await copyProfileText('magnet:?xt=urn:btih:' + hash +
        '&tr=https://ipleak.net/announce.php%3Fh%3D' + hash + '&dn=ipleak.net+torrent+detection');
      if (token !== this.epoch || !this.online) {
        return;
      }
      this.magnet = hash;
      this.torrentNote = '请在 BT 客户端中打开磁力链接';
      this.pollTorrent(token, true);
    } catch {
      this.torrentNote = '复制失败，请重试';
    }
  }

  private expand(id: string): void {
    this.getUIContext().animateTo({ duration: 210, curve: Curve.EaseOut }, (): void => {
      this.open = this.open.includes(id) ? this.open.filter((value: string) => value !== id) : this.open.concat(id);
    });
  }

  private color(level: number): Resource {
    if (level === 3) {
      return $r('app.color.ui_error');
    }
    return level === 0 ? $r('app.color.ui_accent') : $r('app.color.ui_secondary');
  }

  @Builder
  webLink(name: string, index: number) {
    Button(name).height(44).fontSize(14).padding({ left: 10, right: 10 })
      .id('hdy-check-web-' + index).fontColor($r('app.color.ui_accent')).backgroundColor(Color.Transparent)
      .onClick((): void => { this.openPage(index); })
  }

  @Builder
  extraChecks() {
    Column() {
      Row() {
        Text('服务可用性').fontSize(16).fontColor($r('app.color.ui_text')).layoutWeight(1)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize('14vp').fontColor([$r('app.color.ui_secondary')])
      }.width('100%').height(58).accessibilityGroup(true).id('hdy-check-services')
      .onClick((): void => this.onServices())
      Divider().opacity(0.35)
      Row() {
        Text('浏览器隐私').fontSize(16).fontColor($r('app.color.ui_text')).layoutWeight(1)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize('14vp').fontColor([$r('app.color.ui_secondary')])
          .rotate({ angle: this.open.includes('browser') ? 90 : 0 })
      }.width('100%').height(58).accessibilityGroup(true).id('hdy-check-browser')
      .onClick((): void => this.expand('browser'))
      if (this.open.includes('browser')) {
        Column() {
          this.detail({ label: '设备时区', text: this.zone || '未知', note: this.zoneNote() })
          this.detail({ label: '首选语言', text: this.languages || '未知', note: '' })
          Text('网站可以读取时区和语言。仅向信任的网站开放定位。隐私浏览能隔离 Cookie，仍可能被浏览器指纹识别。')
            .fontSize(14).fontColor($r('app.color.ui_secondary'))
          Flex({ wrap: FlexWrap.Wrap }) {
            this.webLink('IPLeak 地址检测', 0)
            this.webLink('EFF 指纹检测', 1)
          }
          Text('隐私浏览器官网').fontColor($r('app.color.ui_secondary')).fontSize(13).margin({ top: 8 })
          Flex({ wrap: FlexWrap.Wrap }) {
            this.webLink('Mullvad', 2)
            this.webLink('Tor', 3)
            this.webLink('LibreWolf', 4)
            this.webLink('Brave', 5)
          }
        }.alignItems(HorizontalAlign.Start).width('100%').padding({ bottom: 8 })
        .transition(TransitionEffect.OPACITY)
      }
    }.padding({ left: 16, right: 16 }).borderRadius(18).backgroundColor($r('app.color.ui_surface'))
  }

  @Builder
  summary() {
    Column({ space: 14 }) {
      Stack() {
        Circle().width(98).height(98).fill($r('app.color.ui_container'))
        if (this.running) {
          LoadingProgress().color($r('app.color.ui_accent')).width(100).height(100)
        }
        SymbolGlyph(this.level === 3 ? $r('sys.symbol.exclamationmark_circle') : $r('sys.symbol.lock_shield'))
          .fontSize('48vp').fontColor([this.color(this.level)])
          .scale({ x: this.running ? 0.88 : 1, y: this.running ? 0.88 : 1 })
          .animation({ duration: 260, curve: Curve.EaseOut })
      }
      if (this.running || this.title) {
        Text(this.running ? '正在检测  ' + this.count + (this.networkPage ? ' / 14' : ' / 7') : this.title)
          .fontSize(21).fontWeight(FontWeight.Medium).textAlign(TextAlign.Center)
          .fontColor($r('app.color.ui_text')).id('hdy-check-summary')
      }
      if (this.note || (!this.running && !this.completed)) {
        Text(this.note || (this.networkPage ? '直接检查认证页面、DNS、TLS、QUIC 和 IPv6。' :
          (this.online ? '对比公网地址、DNS、WebRTC 和分流设置。' : '连接 VPN 后可以检查泄漏。')))
          .fontSize(15).fontColor($r('app.color.ui_secondary')).textAlign(TextAlign.Center)
      }
      if (this.online || this.networkPage) {
        Button(this.running ? '停止' : (this.completed ? '重新检查' : '开始检查'))
          .height(48).width('100%').fontSize(16)
          .enabled(this.networkPage ? this.idle : this.online && !this.changing)
          .id(this.running ? 'hdy-check-stop' : 'hdy-check-start')
          .backgroundColor($r('app.color.ui_accent')).fontColor($r('app.color.ui_control'))
          .onClick((): void => this.check())
      } else if (this.idle) {
        Button('检查当前网络').height(48).width('100%').id('hdy-network-check')
          .fontColor($r('app.color.ui_control')).backgroundColor($r('app.color.ui_accent'))
          .onClick((): void => this.onNetwork())
      }
    }.padding(20).width('100%').borderRadius(22)
    .backgroundColor(this.surface ? Color.Transparent : $r('app.color.ui_surface')).systemMaterial(this.surface)
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 8 })))
  }

  @Builder
  detail(row: CheckRow) {
    Column({ space: 4 }) {
      Text(row.label).fontSize(13).fontColor($r('app.color.ui_secondary'))
      Text(row.text).fontSize(15).fontColor($r('app.color.ui_text')).copyOption(CopyOptions.LocalDevice)
        .wordBreak(WordBreak.BREAK_ALL)
      if (row.note) {
        Text(row.note).fontSize(13).fontColor($r('app.color.ui_secondary'))
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding({ bottom: 14 })
  }

  @Builder
  result(card: CheckCard) {
    Column() {
      Row({ space: 9 }) {
        SymbolGlyph(card.level === 0 ? $r('sys.symbol.checkmark_circle_fill') :
          (card.level === 3 ? $r('sys.symbol.xmark_circle_fill') : $r('sys.symbol.info_circle')))
          .fontSize('20vp').fontColor([this.color(card.level)])
        Text(card.name).fontSize(16).fontColor($r('app.color.ui_text')).layoutWeight(1)
        Text(this.running && !this.networkPage ? '检测中' : card.status)
          .fontSize(14).fontColor(this.color(card.level)).constraintSize({ maxWidth: '51%' })
        if (card.rows.length) {
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize('14vp').fontColor([$r('app.color.ui_secondary')])
            .rotate({ angle: this.open.includes(card.id) ? 90 : 0 })
        }
      }.width('100%').constraintSize({ minHeight: 62 }).padding({ top: 8, bottom: 8 })
      .id('hdy-check-' + card.id).accessibilityGroup(true)
      .onClick((): void => { if (card.rows.length) { this.expand(card.id); } })
      if (this.open.includes(card.id)) {
        Column() {
          ForEach(card.rows, (row: CheckRow) => {
            this.detail(row)
          }, (row: CheckRow, i: number): string => i.toString() + row.text + row.label + row.note)
        }.alignItems(HorizontalAlign.Start).width('100%').id('hdy-check-details-' + card.id)
        .transition(TransitionEffect.OPACITY)
      }
    }.width('100%').padding({ left: 16, right: 16 })
    .backgroundColor($r('app.color.ui_surface')).borderRadius(18)
  }

  build() {
    Column() {
      Row({ space: 8 }) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.arrow_left')).fontSize('21vp').fontColor([$r('app.color.ui_text')])
        }
        .width(44).height(44).backgroundColor(Color.Transparent)
        .id('hdy-check-back').accessibilityText('返回')
        .onClick((): void => this.onBack())
        Text(this.networkPage ? '网络检查' : '泄漏检查').fontSize(22).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.ui_text')).layoutWeight(1)
      }.width('100%').constraintSize({ minHeight: 64 }).padding({ left: 10, right: 16 })
      Scroll() {
        Column({ space: 12 }) {
          this.summary()
          ForEach(this.cards, (card: CheckCard) => {
            this.result(card)
          }, (card: CheckCard): string => JSON.stringify(card))
          if (this.completed && this.online) {
            this.extraChecks()
            Column({ space: 8 }) {
              Row({ space: 10 }) {
                Text('BT 客户端').fontSize(16).fontColor($r('app.color.ui_text')).layoutWeight(1)
                Button(this.magnet ? '停止查询' : '复制测试链接').height(44).fontSize(14).id('hdy-torrent')
                  .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_container'))
                  .onClick((): void => { this.torrent(); })
              }.width('100%')
              Text(this.torrentNote || '将链接粘贴到 BT 客户端后，ipleak.net 会收到它的公网地址和端口。')
                .fontColor($r('app.color.ui_secondary')).fontSize(13).width('100%')
            }.padding(16).borderRadius(18).backgroundColor($r('app.color.ui_surface'))
          }
        }.padding({ left: 16, right: 16, top: 4, bottom: 16 }).width('100%')
      }.width('100%').layoutWeight(1).scrollBar(BarState.Off).align(Alignment.Top)
    }.width('100%').height('100%')
  }
}
