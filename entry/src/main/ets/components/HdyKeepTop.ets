import { common } from '@kit.AbilityKit';
import { uiMaterial } from '@kit.ArkUI';
import { ANSWERING, DEFAULT_KEEP, firstFoundCount, KEEP_ALL, KeepChoice, keepChoices, keepCount, KeepKinds,
  keepLabel, keepSettings, KeepTop, toggleKeep } from '../profiles/KeepTop';
import { ProfileStore, VpnProfile } from '../profiles/ProfileStore';
import { statusDelay } from '../profiles/NodeDiagnostics';
import { HdySetting } from '../settings/SettingsWidgets';
import { HdyNodeIcon } from './HdyNodeIcon';
import { nodeLabel, nodeRegion } from './NodeRegion';
import { nodeMaterial } from './Material';

const COUNTS: number[] = [3, 5, 10, 20, 50, 100];
const DOTS: number[] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15];
const LATENCY: number[] = [0, 100, 200, 300, 500, 1000];
const STATUS: string[] = ['全部', '有响应', '无响应', '未测速', '已选'];
const PAGE: number = 48;

function pretty(key: string): string {
  switch (key) {
    case 'shadowsocks': return 'Shadowsocks';
    case 'trojan': return 'Trojan';
    case 'vmess': return 'VMess';
    case 'hysteria2': return 'Hysteria 2';
    case 'grpc': return 'gRPC';
    case 'httpupgrade': return 'HTTPUpgrade';
    case 'mkcp': return 'mKCP';
    default: return key.toUpperCase();
  }
}

@Component
export struct HdyKeepTop {
  @Prop profile: VpnProfile;
  @Prop delays: number[] = [];
  onBack: () => void = (): void => {};
  onKeep: (profile: VpnProfile, value: KeepTop) => Promise<boolean> = async (): Promise<boolean> => false;
  @State private draft: KeepTop = keepSettings();
  @State private manual: boolean = false;
  @State private loading: boolean = true;
  @State private busy: boolean = false;
  @State private failed: boolean = false;
  @State private types: KeepChoice[] = [];
  @State private countries: KeepChoice[] = [];
  @State private transports: KeepChoice[] = [];
  @State private reality: boolean = false;
  @State private expanded: boolean = false;
  @State private matching: number = 0;
  @State private rows: number[] = [];
  @State private limit: number = PAGE;
  @State private filter: number = 0;
  @State private byDelay: boolean = false;
  @State private query: string = '';
  @State private picked: string[] = [];
  @State private country: string = '';
  @State private protocol: string = '';
  @State private transport: string = '';
  private regions: string[] = [];
  private active: boolean = false;
  private kinds: KeepKinds = { types: [], transports: [], security: [] };
  private readonly surface: uiMaterial.Material | undefined = nodeMaterial();

  aboutToAppear(): void {
    this.active = true;
    this.draft = keepSettings(this.profile.keepTop, this.profile.keepHeader);
    this.manual = this.draft.tags.length > 0;
    const present = new Set<string>(this.profile.nodes);
    this.picked = this.draft.tags.filter((name: string): boolean => present.has(name));
    this.load();
  }

  aboutToDisappear(): void {
    this.active = false;
  }

  private async load(): Promise<void> {
    this.failed = false;
    this.loading = true;
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const kinds = await new ProfileStore(ctx).keepKinds(this.profile);
      if (!this.active) {
        return;
      }
      this.kinds = kinds;
      this.regions = this.profile.nodes.map((tag: string): string => nodeRegion(tag).toUpperCase());
      this.countries = keepChoices(this.regions, this.draft.countries, true);
      this.types = keepChoices(kinds.types, this.draft.protocols);
      this.transports = keepChoices(kinds.transports, this.draft.transports);
      this.reality = this.draft.security.includes('reality') || kinds.security.includes('reality');
      this.recount();
      if (this.manual) {
        this.search();
      }
    } catch {
      this.failed = true;
    } finally {
      this.loading = false;
    }
  }

  private recount(): void {
    this.matching = keepCount(this.kinds, this.draft);
  }

  private choose(n: number): void {
    this.manual = n === 0;
    if (this.manual) {
      this.search();
    } else {
      this.draft.tags = [];
      this.draft.count = n;
      this.draft.follow = false;
    }
  }

  private reset(): void {
    this.draft = keepSettings(undefined, this.profile.keepHeader);
    this.picked = [];
    this.manual = false;
    this.recount();
  }

  private async save(): Promise<void> {
    if (this.busy || this.loading || this.failed || (this.manual && !this.picked.length)) {
      return;
    }
    const next = keepSettings(this.draft, this.profile.keepHeader);
    next.tags = this.manual ? this.picked.slice() : [];
    this.busy = true;
    try {
      if (await this.onKeep(this.profile, next) && this.active) {
        this.onBack();
      }
    } finally {
      this.busy = false;
    }
  }

  private search(): void {
    const input = this.query.trim().toLowerCase();
    const picked = new Set<string>(this.picked);
    const nodes = this.profile.nodes;
    const delays = this.delays;
    const country = this.country;
    const protocol = this.protocol;
    const transport = this.transport;
    const filter = this.filter;
    const rows: number[] = [];
    for (let i = 0; i < nodes.length; ++i) {
      const ms = delays[i] ?? 0;
      if ((country && country !== this.regions[i]) ||
        (protocol && protocol !== this.kinds.types[i]) ||
        (transport && transport !== this.kinds.transports[i]) ||
        (input && !nodes[i].toLowerCase().includes(input)) ||
        (filter === 1 && ms <= 0) || (filter === 2 && ms !== -1) ||
        (filter === 3 && ms !== 0) || (filter === 4 && !picked.has(nodes[i]))) {
        continue;
      }
      rows.push(i);
    }
    if (this.byDelay) {
      rows.sort((a: number, b: number): number =>
        (delays[a] > 0 ? delays[a] : 1e9) - (delays[b] > 0 ? delays[b] : 1e9) || a - b);
    }
    this.limit = PAGE;
    this.rows = rows;
  }

  private selectPage(): void {
    const shown = this.rows.map((i: number): string => this.profile.nodes[i]);
    const chosen = new Set<string>(this.picked);
    const all = shown.every((tag: string): boolean => chosen.has(tag));
    for (const tag of shown) {
      if (all) {
        chosen.delete(tag);
      } else {
        chosen.add(tag);
      }
    }
    this.picked = Array.from(chosen);
    this.search();
  }

  private countOptions(): number[] {
    const values = COUNTS.filter((n: number) => n < this.profile.nodes.length || n === DEFAULT_KEEP);
    if (this.draft.count > 0 && !values.includes(this.draft.count)) {
      values.push(this.draft.count);
    }
    return values.sort((a: number, b: number): number => a - b);
  }

  private selected(type: string, key: string): boolean {
    switch (type) {
      case 'fastest': return !this.manual && this.draft.count > 0;
      case 'count': return !this.manual && this.draft.count === Number(key);
      case 'all': return !this.manual && this.draft.count === KEEP_ALL;
      case 'answering': return !this.manual && this.draft.count === ANSWERING;
      case 'manual': return this.manual;
      case 'ping': return this.draft.maxPing === Number(key);
      case 'country': return this.draft.countries.includes(key);
      case 'protocol': return this.draft.protocols.includes(key);
      case 'transport': return this.draft.transports.includes(key);
      case 'reality': return this.draft.security.includes('reality');
      default: return false;
    }
  }

  private pick(type: string, key: string): void {
    switch (type) {
      case 'fastest': this.choose(this.draft.count > 0 ? this.draft.count : DEFAULT_KEEP); break;
      case 'count': this.choose(Number(key)); break;
      case 'all': this.choose(KEEP_ALL); break;
      case 'answering': this.choose(ANSWERING); break;
      case 'manual': this.choose(0); break;
      case 'ping': this.draft.maxPing = Number(key); break;
      case 'country': this.draft.countries = toggleKeep(this.draft.countries, key); break;
      case 'protocol': this.draft.protocols = toggleKeep(this.draft.protocols, key); break;
      case 'transport': this.draft.transports = toggleKeep(this.draft.transports, key); break;
      case 'reality': this.draft.security = toggleKeep(this.draft.security, 'reality'); break;
    }
    this.recount();
  }

  private maxRunning(): number {
    const total = this.matching || this.profile.nodes.length;
    return this.draft.count > 0 ? Math.min(total, this.draft.count) : total;
  }

  @Builder
  chip(type: string, key: string, label: string) {
    Button({ type: ButtonType.Capsule }) {
      Row({ space: 5 }) {
        if (type === 'country') {
          HdyNodeIcon({ label: '', server: key, exit: key, diameter: 18 })
        }
        if (this.selected(type, key)) {
          SymbolGlyph($r('sys.symbol.checkmark')).fontSize('14vp').fontColor([$r('app.color.ui_accent')])
        }
        Text(label).fontSize(14).maxFontScale(1.35).maxLines(1)
          .fontColor(this.selected(type, key) ? $r('app.color.ui_accent') : $r('app.color.ui_text'))
      }
    }.constraintSize({ minHeight: 42, maxWidth: '100%' }).padding({ left: 12, right: 12 })
    .margin({ right: 6, bottom: 6 })
    .backgroundColor(this.selected(type, key) ? $r('app.color.ui_container') : $r('app.color.ui_surface'))
    .id('hdy-keep-' + type + (key ? '-' + key.toLowerCase() : ''))
    .accessibilitySelected(this.selected(type, key)).accessibilityText(label)
    .animation({ duration: 160, curve: Curve.EaseOut })
    .onClick((): void => this.pick(type, key))
  }

  @Builder
  title(text: string) {
    Text(text).fontSize(15).fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_text'))
      .margin({ top: 6, bottom: 2 })
  }

  @Builder
  heading() {
    Row({ space: 6 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.arrow_left')).fontSize('21vp').fontColor([$r('app.color.ui_text')])
      }.width(44).height(44).backgroundColor(Color.Transparent)
      .id('hdy-keep-back').accessibilityText('返回').onClick((): void => this.onBack())
      Text('保留节点').fontSize(20).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.ui_text')).layoutWeight(1)
      Button('恢复默认').height(44).fontSize(14).padding({ left: 12, right: 12 })
        .id('hdy-keep-reset').fontColor($r('app.color.ui_accent')).backgroundColor(Color.Transparent)
        .onClick((): void => this.reset())
    }.width('100%')
    Flex({ wrap: FlexWrap.Wrap }) {
      this.chip('fastest', '', '最快')
      this.chip('answering', '', '有响应')
      this.chip('all', '', '全部')
      this.chip('manual', '', '手选')
    }.width('100%')
  }

  @Builder
  settings() {
    Scroll() {
      Column({ space: 8 }) {
        if (this.draft.count > 0) {
          Row({ space: 5 }) {
            ForEach(DOTS.slice(0, Math.min(16, this.profile.nodes.length)),
              (i: number) => {
                Circle().width(9).height(9).fill(i < this.maxRunning() ?
                  $r('app.color.ui_accent') : $r('app.color.ui_divider'))
                  .scale({ x: i < this.maxRunning() ? 1 : 0.75, y: i < this.maxRunning() ? 1 : 0.75 })
                  .animation({ duration: 220, curve: Curve.EaseOut, delay: 12 * i })
              }, (i: number): string => i.toString())
            Blank()
            Text(this.maxRunning() + ' / ' + this.profile.nodes.length).fontSize(14).fontColor($r('app.color.ui_text'))
          }.width('100%').constraintSize({ minHeight: 38 }).padding({ left: 14, right: 14 })
          .backgroundColor(this.surface ? Color.Transparent : $r('app.color.ui_surface')).borderRadius(20)
          .systemMaterial(this.surface)
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.countOptions(), (n: number) => {
              this.chip('count', n.toString(), n.toString())
            }, (n: number): string => n.toString())
          }.width('100%')
          HdySetting({ icon: $r('sys.symbol.bolt_fill'), label: '快速筛选',
            switchRow: true, checked: this.draft.quick, onSwitch: (v: boolean): void => { this.draft.quick = v; }
          }).id('hdy-keep-quick')
          if (firstFoundCount(this.draft.count) < this.profile.nodes.length) {
            HdySetting({ icon: $r('sys.symbol.checkmark_circle_fill'), label: '够数即停',
              summary: '收到 ' + firstFoundCount(this.draft.count) + ' 个响应后保留最快 ' + this.draft.count + ' 个',
              switchRow: true, checked: this.draft.firstFound,
              onSwitch: (v: boolean): void => { this.draft.firstFound = v; }
            }).id('hdy-keep-first')
          }
        }
        this.title('延迟上限（ms）')
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(LATENCY, (n: number) => {
            this.chip('ping', n.toString(), n === 0 ? '不限' : '≤ ' + n)
          }, (n: number): string => n.toString())
        }.width('100%')
        if (this.types.length > 1 || this.draft.protocols.length || this.reality) {
          this.title('协议')
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.types, (item: KeepChoice) => {
              this.chip('protocol', item.key, pretty(item.key))
            }, (item: KeepChoice): string => item.key)
            if (this.reality) {
              this.chip('reality', '', 'REALITY')
            }
          }.width('100%')
        }
        if (this.transports.length > 1 || this.draft.transports.length) {
          this.title('传输方式')
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.transports, (item: KeepChoice) => {
              this.chip('transport', item.key, pretty(item.key))
            }, (item: KeepChoice): string => item.key)
          }.width('100%')
        }
        if (this.countries.length) {
          this.title('地区')
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.countries.slice(0, this.expanded ? this.countries.length : 12), (item: KeepChoice) => {
              this.chip('country', item.key, item.key + ' · ' + item.count)
            }, (item: KeepChoice): string => item.key)
          }.width('100%')
          if (this.countries.length > 12) {
            Button(this.expanded ? '收起' : '显示全部地区').height(44).fontSize(14)
              .fontColor($r('app.color.ui_accent')).backgroundColor(Color.Transparent)
              .onClick((): void => { this.expanded = !this.expanded; })
          }
        }
        if (!this.matching && this.kinds.types.length) {
          Text('没有符合协议和传输要求的节点，将使用全部协议。').fontSize(14)
            .fontColor($r('app.color.ui_error')).id('hdy-keep-empty')
        }
        if (this.draft.follow) {
          Text(this.profile.keepHeader === undefined ? '默认保留最快 5 个节点' : '跟随订阅设置')
            .fontColor($r('app.color.ui_secondary')).fontSize(14)
        }
      }.width('100%').alignItems(HorizontalAlign.Start).padding({ bottom: 12 })
    }.width('100%').layoutWeight(1).scrollBar(BarState.Off).align(Alignment.Top)
  }

  @Builder
  pickerMenu() {
    Menu() {
      ForEach(STATUS, (label: string, i: number) => {
        MenuItem({ content: label }).selected(i === this.filter).selectIcon(true)
          .onClick((): void => { this.filter = i; this.search(); })
      }, (label: string): string => label)
      if (this.types.length > 1) {
        MenuItem({ content: '协议', builder: this.protocolMenu })
      }
      if (this.transports.length > 1) {
        MenuItem({ content: '传输方式', builder: this.transportMenu })
      }
      if (this.countries.length) {
        MenuItem({ content: '地区', builder: this.countryMenu })
      }
      MenuItem({ content: '按延迟排序' }).selected(this.byDelay).selectIcon(true)
        .onClick((): void => { this.byDelay = !this.byDelay; this.search(); })
    }
  }

  @Builder
  protocolMenu() {
    Menu() {
      MenuItem({ content: '不限' }).onClick((): void => { this.protocol = ''; this.search(); })
      ForEach(this.types, (item: KeepChoice) => {
        MenuItem({ content: pretty(item.key) }).selected(item.key === this.protocol).selectIcon(true)
          .onClick((): void => { this.protocol = item.key; this.search(); })
      }, (item: KeepChoice): string => item.key)
    }
  }

  @Builder
  transportMenu() {
    Menu() {
      MenuItem({ content: '不限' }).onClick((): void => { this.transport = ''; this.search(); })
      ForEach(this.transports, (item: KeepChoice) => {
        MenuItem({ content: pretty(item.key) }).selected(item.key === this.transport).selectIcon(true)
          .onClick((): void => { this.transport = item.key; this.search(); })
      }, (item: KeepChoice): string => item.key)
    }
  }

  @Builder
  countryMenu() {
    Menu() {
      MenuItem({ content: '不限' }).onClick((): void => { this.country = ''; this.search(); })
      ForEach(this.countries, (item: KeepChoice) => {
        MenuItem({ content: item.key + ' · ' + item.count }).selected(item.key === this.country).selectIcon(true)
          .onClick((): void => { this.country = item.key; this.search(); })
      }, (item: KeepChoice): string => item.key)
    }
  }

  @Builder
  picker() {
    Row({ space: 6 }) {
      Search({ value: this.query, placeholder: '搜索节点' }).layoutWeight(1).height(46).id('hdy-pick-query')
        .backgroundColor($r('app.color.ui_surface'))
        .onChange((text: string): void => { this.query = text; this.search(); })
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.slider_horizontal_2')).fontSize('21vp').fontColor([$r('app.color.ui_text')])
      }.width(44).height(44).backgroundColor(Color.Transparent)
      .accessibilityText('筛选手选列表').bindMenu(this.pickerMenu).id('hdy-pick-menu')
    }.width('100%')
    Row({ space: 6 }) {
      Text('匹配 ' + this.rows.length + ' 个').fontSize(14).fontColor($r('app.color.ui_secondary')).layoutWeight(1)
      Button('全选或取消').height(44).fontSize(14).padding({ left: 10, right: 10 })
        .fontColor($r('app.color.ui_accent')).backgroundColor(Color.Transparent)
        .enabled(this.rows.length > 0).onClick((): void => this.selectPage()).id('hdy-pick-all')
      Button('清空').height(44).fontSize(14).padding({ left: 10, right: 10 })
        .fontColor($r('app.color.ui_accent')).backgroundColor(Color.Transparent)
        .onClick((): void => { this.picked = []; this.search(); }).id('hdy-pick-clear')
    }.width('100%')
    List({ space: 4 }) {
      ForEach(this.rows.slice(0, this.limit), (i: number) => {
        ListItem() {
          Row({ space: 10 }) {
            HdyNodeIcon({ label: this.profile.nodes[i], diameter: 28 })
            Column({ space: 3 }) {
              Text(nodeLabel(this.profile.nodes[i])).fontSize(16).fontColor($r('app.color.ui_text'))
                .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(pretty(this.kinds.types[i] ?? '') + (this.delays[i] ? ' · ' + statusDelay(this.delays[i]) : ''))
                .fontSize(13).fontColor($r('app.color.ui_secondary'))
            }.alignItems(HorizontalAlign.Start).layoutWeight(1)
            Checkbox().select(this.picked.includes(this.profile.nodes[i])).selectedColor($r('app.color.ui_accent'))
              .hitTestBehavior(HitTestMode.None)
          }.padding({ left: 14, right: 4, top: 9, bottom: 9 }).constraintSize({ minHeight: 60 }).width('100%')
          .id('hdy-pick-' + i).accessibilityGroup(true).accessibilitySelected(this.picked.includes(this.profile.nodes[i]))
          .onClick((): void => { this.picked = toggleKeep(this.picked, this.profile.nodes[i]); })
        }
      }, (i: number): string => 'pick-' + i)
      if (this.limit < this.rows.length) {
        ListItem() {
          Button('显示更多').height(44).fontSize(15).width('100%')
            .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_surface'))
            .onClick((): void => { this.limit += PAGE; })
        }
      }
    }.width('100%').layoutWeight(1).scrollBar(BarState.Off).edgeEffect(EdgeEffect.Spring)
  }

  build() {
    Column({ space: 7 }) {
      this.heading()
      if (this.loading) {
        LoadingProgress().width(32).height(32).color($r('app.color.ui_accent'))
        Blank()
      } else if (this.failed) {
        Text('无法加载节点').fontSize(15).fontColor($r('app.color.ui_error'))
        Button('重试').height(44).onClick((): void => { this.load(); })
        Blank()
      } else if (this.manual) {
        this.picker()
      } else {
        this.settings()
      }
      Button(this.busy ? '保存中…' : (this.manual ? '保留所选 · ' + this.picked.length : '应用 · ' + keepLabel(this.draft)))
        .width('100%').height(48).id('hdy-keep-apply').fontSize(16)
        .enabled(!this.loading && !this.failed && (!this.manual || this.picked.length > 0))
        .fontColor($r('app.color.ui_control')).backgroundColor($r('app.color.ui_accent'))
        .onClick((): void => { this.save(); })
    }.width('100%').height('100%').enabled(!this.busy)
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ x: 14 })))
  }
}
