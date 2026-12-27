import { uiMaterial } from '@kit.ArkUI';
import { SpeedPlan, SpeedSelection, planSpeed, speedText } from '../profiles/SpeedPlan';
import { useEnglish } from '../settings/Experience';
import { nodeMaterial } from './Material';

@Component
export struct HdySpeedTest {
  @Prop index: number;
  @Prop count: number;
  @Prop candidates: number[] = [];
  @Prop delays: number[] = [];
  @Prop startDirection: string = '';
  @Prop busy: boolean = false;
  @Prop allowClear: boolean = true;
  onClose: () => void = (): void => {};
  onRun: (plan: SpeedPlan) => void = (_plan: SpeedPlan): void => {};
  onClear: () => void = (): void => {};
  @StorageProp('hdyLanguage') private language: string = 'system';
  @StorageLink('hdySpeedDirection') private savedDirection: string = 'upload';
  @StorageLink('hdySpeedSize') private savedSize: number = 1;
  @StorageLink('hdySpeedLimit') private savedLimit: number = 20;
  @State private mode: string = 'upload';
  @State private megabytes: number = 1;
  @State private limit: number = 20;
  @State private selection: SpeedSelection = { plan: { direction: 'upload', size: 1 }, count: 0, total: 0 };
  private readonly surface: uiMaterial.Material | undefined = nodeMaterial();

  aboutToAppear(): void {
    this.mode = this.startDirection || this.savedDirection;
    this.megabytes = this.savedSize;
    this.limit = this.savedLimit;
    this.updatePlan();
  }

  private updatePlan(): void {
    this.selection = planSpeed(this.index, this.count, this.candidates, this.delays, this.mode, this.megabytes, this.limit);
  }

  private choose(kind: string, key: string): void {
    if (kind === '') {
      this.mode = key;
    } else if (kind === 'size-') {
      this.megabytes = Number(key);
    } else {
      this.limit = Number(key);
    }
    this.updatePlan();
  }

  private start(): void {
    if (this.busy || this.selection.count < 1) {
      return;
    }
    this.savedDirection = this.mode;
    this.savedSize = this.megabytes;
    if (this.index === -1) {
      this.savedLimit = this.limit;
    }
    this.onRun(this.selection.plan);
  }

  private limits(): string[] {
    return ['5', '10', '20', '50'].filter((x: string): boolean => Number(x) < this.candidates.length).concat('0');
  }

  private text(zh: string, en: string): string {
    return useEnglish(this.language) ? en : zh;
  }

  private directions(): string[] {
    return useEnglish(this.language) ? ['↓ Download', '↑ Upload', '⇅ Both'] : ['↓ 下载', '↑ 上传', '⇅ 双向'];
  }

  private limitLabels(): string[] {
    const all = this.text('全部', 'All');
    const top = this.text('前 ', 'Top ');
    return this.limits().map((key: string): string => key === '0' ? all : top + key);
  }

  private estimate(): string {
    if (this.selection.count > 0) {
      return this.text('约 ', 'About ') + speedText(this.selection.total);
    }
    if (!this.candidates.length) {
      return this.text('没有可测节点', 'No proxies to test');
    }
    return this.text('请先测延迟或选择全部', 'Check latency first or select All');
  }

  private details(): string {
    const count = this.selection.count;
    if (useEnglish(this.language)) {
      return (count === 1 ? '1 proxy' : count + ' proxies') + ' · Cloudflare · Excludes protocol overhead';
    }
    return '共 ' + count + ' 个节点 · Cloudflare · 另有协议开销';
  }

  @Builder
  label(value: string) {
    Text(value).fontSize(14).fontColor($r('app.color.ui_secondary')).width('100%').padding({ left: 6, top: 4 })
  }

  private chosen(kind: string, key: string): boolean {
    if (kind === '') {
      return key === this.mode;
    }
    if (kind === 'size-') {
      return Number(key) === this.megabytes;
    }
    return Number(key) === (this.limit >= this.candidates.length ? 0 : this.limit);
  }

  @Builder
  segments(kind: string, keys: string[], labels: string[]) {
    Row({ space: 2 }) {
      ForEach(keys, (key: string, i: number) => {
        Button({ type: ButtonType.Capsule }) {
          Text(labels[i]).fontWeight(this.chosen(kind, key) ? FontWeight.Medium : FontWeight.Regular)
            .minFontSize(11).maxFontSize(15).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .fontColor(this.chosen(kind, key) ? $r('app.color.ui_accent') : $r('app.color.ui_text'))
        }
        .id('hdy-speed-' + kind + key).accessibilitySelected(this.chosen(kind, key))
        .padding({ left: 4, right: 4 }).layoutWeight(1).height(44)
        .backgroundColor(this.chosen(kind, key) ? $r('app.color.ui_container') : Color.Transparent)
        .systemMaterial(this.chosen(kind, key) ? this.surface : undefined)
        .animation({ duration: 180, curve: Curve.EaseInOut })
        .onClick((): void => this.choose(kind, key))
      }, (key: string): string => kind + key)
    }.padding(3).width('100%').borderRadius(25).backgroundColor($r('app.color.ui_surface'))
  }

  build() {
    Column({ space: 14 }) {
      Scroll() {
        Column({ space: 12 }) {
          Text(this.text('带宽测速', 'Speed test')).fontSize(21).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.ui_text'))
          this.segments('', ['download', 'upload', 'both'], this.directions())
          this.label(this.text('每个节点 · 每个方向', 'Data per proxy in each direction'))
          this.segments('size-', ['1', '5', '10', '50'], ['1 MB', '5 MB', '10 MB', '50 MB'])
          if (this.index === -1 && this.candidates.length > 1) {
            this.label(this.text('按延迟从低到高', 'Lowest latency first'))
            this.segments('limit-', this.limits(), this.limitLabels())
          }
          Column({ space: 7 }) {
            Text(this.estimate()).textAlign(TextAlign.Center)
              .fontSize(20).fontWeight(FontWeight.Medium).id('hdy-speed-estimate')
              .fontColor(this.selection.total >= 500 ? $r('app.color.ui_error') : $r('app.color.ui_accent'))
            if (this.selection.count > 0) {
              Text(this.details()).fontSize(13)
                .fontColor($r('app.color.ui_secondary')).textAlign(TextAlign.Center)
            }
          }.padding(18).width('100%').borderRadius(18).backgroundColor($r('app.color.ui_surface'))
          .animation({ duration: 220, curve: Curve.EaseOut })
        }.width('100%').padding({ top: 6, bottom: 10 })
      }.scrollBar(BarState.Off).layoutWeight(1).align(Alignment.Top)
      Row({ space: 8 }) {
        if (this.allowClear) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.trash')).fontColor([$r('app.color.ui_error')]).fontSize('20vp')
          }.id('hdy-speed-clear').width(48).height(48).backgroundColor($r('app.color.ui_surface'))
          .accessibilityText(this.text('清除带宽测速结果', 'Clear speed test results'))
          .enabled(!this.busy).onClick((): void => this.onClear())
        }
        Button(this.text('取消', 'Cancel')).id('hdy-speed-cancel').height(48).layoutWeight(1)
          .padding({ left: 8, right: 8 }).fontSize(16)
          .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
          .onClick((): void => this.onClose())
        Button(this.text('开始测速', 'Start test')).id('hdy-speed-start').height(48).layoutWeight(1.4)
          .padding({ left: 8, right: 8 }).fontSize(16)
          .enabled(!this.busy && this.selection.count > 0)
          .backgroundColor($r('app.color.ui_accent')).fontColor($r('app.color.ui_control'))
          .onClick((): void => this.start())
      }.width('100%')
    }.width('100%').height('100%').constraintSize({ maxWidth: 430 })
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 10 })))
  }
}
