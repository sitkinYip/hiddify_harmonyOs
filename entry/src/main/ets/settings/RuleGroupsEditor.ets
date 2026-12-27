import { HdySpeedTest } from '../components/HdySpeedTest';
import { pairRate } from '../components/NodeRate';
import { NodeView } from '../profiles/NodeSession';
import { SpeedPlan } from '../profiles/SpeedPlan';
import { statusDelay, warningLabel } from '../profiles/NodeDiagnostics';
import { uiMaterial } from '@kit.ArkUI';
import { HdyNodeIcon } from '../components/HdyNodeIcon';
import { nodeMaterial } from '../components/Material';
import { VpnProfile } from '../profiles/ProfileStore';
import { AppSettings, copySettings, RuleChoice } from './SettingsStore';
import { ruleMatches, parseProxyExpression, selectRuleChoice } from './RouteModel';

@Component
export struct HdyRuleGroup {
  @Prop config: AppSettings;
  @Prop profile: VpnProfile;
  @Prop filter: string;
  @Prop view: NodeView | undefined = undefined;
  @Prop warnings: string[] = [];
  @State private speed: number = -2;
  onInfo: (index: number) => void = (): void => {};
  onTest: (op: string, index: number, plan?: SpeedPlan) => void = (): void => {};
  onCommit: (next: AppSettings) => void = (_next: AppSettings): void => {};
  @State private members: number[] = [];
  @State private ready: boolean = false;
  @State private errorText: string = '';
  @State private mode: string = 'default';
  @State private selected: string = '';
  @State private query: string = '';
  @State private limit: number = 64;
  private disposed: boolean = false;
  private readonly surface: uiMaterial.Material | undefined = nodeMaterial();

  aboutToAppear(): void {
    this.preview();
  }

  aboutToDisappear(): void {
    this.disposed = true;
  }

  private async preview(): Promise<void> {
    try {
      const candidates = await ruleMatches(this.filter, this.profile.nodes);
      if (this.disposed) {
        return;
      }
      this.members = candidates;
      const choice = this.config.ruleChoices?.find((c: RuleChoice): boolean =>
        c.filter === this.filter && c.profile === this.profile.id);
      if (choice && (choice.mode !== 'node' || candidates.includes(this.profile.nodes.indexOf(choice.node)))) {
        this.mode = choice.mode;
        this.selected = choice.node;
      }
    } catch {
      this.errorText = '无法读取匹配节点，请检查正则表达式';
    } finally {
      if (!this.disposed) {
        this.ready = true;
      }
    }
  }

  private filtered(): number[] {
    const query = this.query.toLowerCase().trim();
    return query ? this.members.filter((i: number): boolean => this.profile.nodes[i].toLowerCase().includes(query)) :
      this.members;
  }

  private apply(): void {
    const next = copySettings(this.config);
    selectRuleChoice(next, { profile: this.profile.id, filter: this.filter, mode: this.mode, node: this.selected });
    this.onCommit(next);
  }

  private pick(mode: string, node: string): void {
    this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut }, (): void => {
      this.selected = node;
      this.mode = mode;
    });
  }

  @Builder
  row(mode: string, title: string, index: number) {
    Row({ space: 12 }) {
      if (index >= 0) {
        HdyNodeIcon({ label: title, diameter: 26 })
          .width(this.view ? 40 : 26).height(44)
          .onClick((): void => {
            if (this.view) {
              this.onInfo(index);
            } else {
              this.pick(mode, title);
            }
          })
      } else {
        SymbolGlyph(mode === 'auto' ? $r('sys.symbol.bolt_fill') : $r('sys.symbol.slider_horizontal_2'))
          .fontSize('21vp').fontColor([$r('app.color.ui_accent')]).width(26)
      }
      Column({ space: 3 }) {
        Text(title).fontSize(16).fontColor($r('app.color.ui_text')).maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (index >= 0 && this.warnings[index]) {
          Text(warningLabel(this.warnings[index])).fontSize(12).fontColor($r('app.color.ui_error'))
        }
        if (index >= 0 && (this.view?.values.downloads[index] || this.view?.values.uploads[index])) {
          Text(pairRate(this.view?.values.downloads[index], this.view?.values.uploads[index]))
            .fontSize(12).fontColor($r('app.color.ui_secondary'))
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      if (this.view && index >= 0) {
        Button(statusDelay(this.view.values.delays[index] || 0, true)).height(44).padding({ left: 6, right: 6 })
          .fontSize(13).fontColor($r('app.color.ui_accent')).backgroundColor(Color.Transparent)
          .enabled(!this.view.testing && !this.view.excluded?.includes(index))
          .id('hdy-rule-ping-' + index).onClick((): void => this.onTest('test', index))
      }
      if (this.mode === mode && (index < 0 || this.selected === title)) {
        SymbolGlyph($r('sys.symbol.checkmark')).fontSize('19vp').fontColor([$r('app.color.ui_accent')])
          .transition(TransitionEffect.OPACITY)
      }
    }.width('100%').constraintSize({ minHeight: 56 }).padding({ left: 14, right: 14, top: 7, bottom: 7 })
    .gesture(LongPressGesture().onAction((): void => {
      if (this.view && index >= 0 && !this.view.testing && !this.view.excluded?.includes(index)) {
        this.speed = index;
      }
    }))
    .accessibilityGroup(!this.view).accessibilitySelected(this.mode === mode && (index < 0 || this.selected === title))
    .id('hdy-rule-pick-' + (index < 0 ? mode : index.toString()))
    .backgroundColor(this.surface ? Color.Transparent : $r('app.color.ui_surface')).systemMaterial(this.surface)
    .borderRadius(16).onClick((): void => this.pick(mode, index >= 0 ? title : ''))
  }

  private candidates(): number[] {
    const omit = new Set<number>((this.view?.excluded ?? []).concat(this.view?.sleeping ?? [], this.view?.invalid ?? []));
    return this.filtered().filter((i: number): boolean => !omit.has(i));
  }

  build() {
    Column() {
      if (this.view && this.speed >= -1) {
        HdySpeedTest({ index: this.speed, count: this.profile.nodes.length, delays: this.view.values.delays,
          candidates: this.candidates(), busy: this.view.testing, allowClear: false,
          onClose: (): void => { this.speed = -2; }, onRun: (plan: SpeedPlan): void => {
            this.onTest('speed', this.speed, plan);
            this.speed = -2;
          } })
      } else {
        this.listing()
      }
    }.width('100%').height('100%')
  }

  @Builder
  listing() {
    Column({ space: 12 }) {
      Text(parseProxyExpression(this.filter).text).fontSize(16).fontColor($r('app.color.ui_secondary'))
        .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
      if (!this.ready) {
        LoadingProgress().width(36).height(36).color($r('app.color.ui_accent'))
      } else if (this.errorText || this.members.length === 0 || this.config.chainStatus === 'extra_security') {
        Text(this.errorText || (this.config.chainStatus === 'extra_security' ? '安全链已启用，使用主代理' :
          '没有匹配节点，使用主代理')).fontSize(15).fontColor($r('app.color.ui_secondary'))
      } else {
        if (this.view) {
          Button(this.view.testing ? '停止测速' : '带宽测速').height(44).width('100%')
            .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_container'))
            .id('hdy-rule-speed').onClick((): void => {
              if (this.view?.testing) {
                this.onTest('cancel', -1);
              } else {
                this.speed = -1;
              }
            })
        }
        if (this.members.length > 8) {
          Search({ value: this.query, placeholder: '搜索匹配节点' }).height(46)
            .onChange((value: string): void => { this.query = value; this.limit = 64; })
        }
        List({ space: 6 }) {
          if (!this.query && this.members.length > 1) {
            ListItem() { this.row('default', '跟随自动选择策略', -1) }
            ListItem() { this.row('auto', '最低延迟', -1) }
            ListItem() { this.row('balance', '负载均衡', -1) }
          }
          ForEach(this.filtered().slice(0, this.limit), (i: number) => {
            ListItem() { this.row('node', this.profile.nodes[i], i) }
          }, (i: number): string => i.toString())
          if (this.limit < this.filtered().length) {
            ListItem() {
              Button('显示更多').width('100%').height(44).backgroundColor(Color.Transparent)
                .fontColor($r('app.color.ui_accent')).onClick((): void => { this.limit += 64; })
            }
          }
        }.width('100%').layoutWeight(1).scrollBar(BarState.Off)
        if (this.members.length > 1) {
          Button('保存').id('hdy-rule-group-save').width('100%').height(48).fontColor($r('app.color.ui_control'))
            .backgroundColor($r('app.color.ui_accent')).onClick((): void => this.apply())
        }
      }
    }.width('100%').height('100%')
  }
}
