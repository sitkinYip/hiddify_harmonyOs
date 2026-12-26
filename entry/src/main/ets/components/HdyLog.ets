export interface SessionEvent {
  id: number;
  time: string;
  message: string;
  warning: boolean;
}

// This is an in-memory view of client activity, never raw native or system logs.
@Component
export struct HdyLog {
  @Prop events: SessionEvent[];
  @Prop connected: boolean;
  onClear: () => void = (): void => {};
  onCheck: () => void = (): void => {};
  @State private paused: boolean = false;
  @State private snapshot: SessionEvent[] = [];
  @State private query: string = '';

  private filtered(): SessionEvent[] {
    const source = this.paused ? this.snapshot : this.events;
    return source.filter((entry: SessionEvent): boolean =>
      entry.message.toLowerCase().includes(this.query) || entry.time.includes(this.query));
  }

  build() {
    Column({ space: 14 }) {
      Row({ space: 4 }) {
        Search({ placeholder: '筛选本次运行的日志' })
          .height(46)
          .backgroundColor($r('app.color.ui_surface'))
          .layoutWeight(1)
          .onChange((text: string): void => { this.query = text.toLowerCase().trim(); })
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(this.paused ? $r('sys.symbol.play_fill') : $r('sys.symbol.pause_fill'))
            .fontSize('18vp')
            .fontColor([$r('app.color.ui_secondary')])
        }
        .backgroundColor(Color.Transparent)
        .width(44).height(44)
        .accessibilityText(this.paused ? '继续' : '暂停')
        .onClick((): void => {
          this.snapshot = this.paused ? [] : this.events.slice();
          this.paused = !this.paused;
        })
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.trash')).fontSize('20vp').fontColor([$r('app.color.ui_secondary')])
        }
        .backgroundColor(Color.Transparent)
        .width(44).height(44)
        .accessibilityText('清空日志')
        .onClick((): void => {
          this.snapshot = [];
          this.onClear();
        })
      }
      .width('100%')
      List({ space: 14 }) {
        ForEach(this.filtered(), (entry: SessionEvent) => {
          ListItem() {
            Row({ space: 12 }) {
              Text(entry.time)
                .fontFamily('monospace')
                .fontSize(13)
                .fontColor($r('app.color.ui_secondary'))
              Text(entry.message)
                .layoutWeight(1)
                .fontSize(15)
                .fontColor(entry.warning ? $r('app.color.ui_error') : $r('app.color.ui_text'))
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)
          }
        }, (entry: SessionEvent): string => entry.id.toString())
      }
      .scrollBar(BarState.Off)
      .layoutWeight(1)
      .width('100%')
      if (this.connected) {
        Button('检查连接')
          .id('hdy-recheck')
          .width('100%').height(48).fontSize(16)
          .backgroundColor($r('app.color.ui_container'))
          .fontColor($r('app.color.ui_accent'))
          .enabled(!this.paused)
          .onClick((): void => this.onCheck())
      }
    }
    .width('100%')
    .height('100%')
  }
}
