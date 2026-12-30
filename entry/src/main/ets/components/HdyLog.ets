import { common } from '@kit.AbilityKit';
import { uiMaterial } from '@kit.ArkUI';
import { util } from '@kit.ArkTS';
import { fileIo, picker } from '@kit.CoreFileKit';
import core from 'libhiddify.so';
import { copyProfileText, saveTextFile } from '../profiles/ProfileOutput';
import { appReport, combinedLogs, defaultLogs, exitDetails, exitTitle, filterLogs, eventTime, logLine, normalizeLog,
  eventDay, GROUPS, LEVELS, SOURCES, SIZES, LogOptions, LogReply, LogPage, SessionEvent } from '../profiles/Journal';
import { nodeMaterial } from './Material';

class LogSource implements IDataSource {
  items: SessionEvent[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): SessionEvent {
    return this.items[index];
  }

  replace(rows: SessionEvent[]): void {
    this.items = rows;
    this.listeners.forEach((listener: DataChangeListener): void => listener.onDataReloaded());
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    this.listeners.push(listener);
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((v: DataChangeListener): boolean => v !== listener);
  }
}

async function saveReport(ctx: common.UIAbilityContext, archive: string): Promise<boolean> {
  try {
    const name = 'Hiddify-' + new Date().toISOString().slice(0, 19).replace(/:/g, '-') + '.zip';
    const uris = await new picker.DocumentViewPicker(ctx).save({ newFileNames: [name] });
    if (!uris.length) {
      return false;
    }
    const bytes = await new util.Base64Helper().decode(archive);
    const buffer = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) as ArrayBuffer;
    const file = await fileIo.open(uris[0], fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    try {
      let written = 0;
      while (written < buffer.byteLength) {
        const n = await fileIo.write(file.fd, written === 0 ? buffer : buffer.slice(written));
        if (n <= 0) {
          throw new Error('incomplete');
        }
        written += n;
      }
    } finally {
      await fileIo.close(file);
    }
    return true;
  } catch {
    throw new Error('archive');
  }
}

@Component
export struct HdyLog {
  @Prop @Watch('eventsChanged') events: SessionEvent[];
  @Prop @Watch('historyChanged') incidentVersion: number = 0;
  incidents: () => SessionEvent[] = (): SessionEvent[] => [];
  @Prop connected: boolean;
  @Prop @Watch('logVisibility') foreground: boolean;
  onClear: () => void = (): void => {};
  onCheck: () => void = (): void => {};
  reportConfig: () => string = (): string => '';
  onCapacity: (n: number) => void = (_n: number): void => {};
  onToast: (message: string) => void = (_message: string): void => {};
  @State private paused: boolean = false;
  @State private prefs: LogOptions = defaultLogs();
  @State private remaining: number = 0;
  @State private count: number = 0;
  @State private query: string = '';
  @State private day: string = '';
  @State private group: number = -1;
  @State private expanded: boolean = false;
  @State private busy: boolean = false;
  @State private exporting: boolean = false;
  @State private failure: boolean = false;
  private source: LogSource = new LogSource();
  private snapshot: SessionEvent[] = [];
  private nativeRows: SessionEvent[] = [];
  private coreHistory: SessionEvent[] = [];
  private appHistory: SessionEvent[] = [];
  private version: string = '';
  private mounted: boolean = false;
  private timer: number = -1;
  private serial: number = 0;
  private readonly surface: uiMaterial.Material | undefined = nodeMaterial();

  aboutToAppear(): void {
    this.mounted = true;
    this.appHistory = this.incidents();
    this.logVisibility();
  }

  aboutToDisappear(): void {
    this.mounted = false;
    this.serial++;
    clearTimeout(this.timer);
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private logVisibility(): void {
    clearTimeout(this.timer);
    if (this.mounted && this.foreground && !this.busy) {
      this.poll();
    }
  }

  private setTimer(): void {
    if (this.mounted && this.foreground) {
      clearTimeout(this.timer);
      this.timer = setTimeout((): void => { this.poll(); }, this.failure ? 2600 : (this.paused ? 1000 : 400));
    }
  }

  private tick(): void {
    this.remaining = Math.max(0, Math.ceil((this.prefs.until - Date.now()) / 1000));
  }

  private async invoke(op: string, value: string = '', options?: LogOptions): Promise<LogReply> {
    const raw = JSON.stringify({ op: op, dir: this.context().filesDir, query: value,
      id: op === 'logGet' ? this.version : '', settings: options ? JSON.stringify(options) :
        (op === 'logArchive' ? this.reportConfig() : ''),
      content: op === 'logArchive' ? appReport(this.events, this.incidents()) : '' });
    const output: Promise<string> = core.command(raw);
    const reply = JSON.parse(await output) as LogReply;
    if (reply.code !== 0 || !reply.journal) {
      throw new Error('journal');
    }
    return reply;
  }

  private applyPage(page: LogPage, force: boolean): void {
    this.failure = false;
    if (force || page.version !== this.version) {
      this.version = page.version;
      this.prefs = page.settings;
      this.nativeRows = (page.rows ?? []).map(normalizeLog);
      this.coreHistory = (page.history ?? []).map(normalizeLog);
      this.coreHistory.forEach((row: SessionEvent): void => { row.group = 2; });
      if (this.paused) {
        this.filter();
      } else {
        this.eventsChanged();
      }
    }
    this.tick();
  }

  private async poll(): Promise<void> {
    if (!this.mounted || this.busy || !this.foreground) {
      return;
    }
    if (this.paused) {
      this.tick();
      this.setTimer();
      return;
    }
    const token = ++this.serial;
    try {
      const output = await this.invoke('logGet');
      if (token === this.serial && this.mounted && output.journal) {
        this.applyPage(output.journal, false);
      }
    } catch {
      if (token === this.serial) {
        this.failure = true;
      }
    }
    if (token === this.serial) {
      this.setTimer();
    }
  }

  private historyChanged(): void {
    if (this.mounted) {
      this.appHistory = this.incidents();
      this.eventsChanged();
    }
  }

  private eventsChanged(): void {
    if (!this.paused) {
      this.snapshot = combinedLogs(this.events, this.nativeRows, this.prefs, this.appHistory.concat(this.coreHistory));
      this.filter();
    }
  }

  private filter(): void {
    const result = filterLogs(this.snapshot, this.prefs, this.query, this.day, this.group);
    this.count = result.length;
    this.source.replace(result);
  }

  private pause(): void {
    this.paused = !this.paused;
    if (!this.paused) {
      this.eventsChanged();
      this.logVisibility();
    }
  }

  private async set(field: string, n: number = 0): Promise<void> {
    if (this.busy) {
      return;
    }
    const opts: LogOptions = { capacity: this.prefs.capacity, level: this.prefs.level, source: this.prefs.source,
      collect: this.prefs.collect, until: this.prefs.until, since: this.prefs.since, previous: this.prefs.previous };
    switch (field) {
      case 'capacity': opts.capacity = n; break;
      case 'level': opts.level = n; break;
      case 'source': opts.source = n; break;
      case 'collect': opts.collect = n; break;
    }
    const op = field === 'clear' ? 'logClear' : (field === 'dismiss' ? 'logDismiss' : 'logSet');
    this.serial++;
    this.busy = true;
    clearTimeout(this.timer);
    try {
      const output = await this.invoke(op, field === 'trace' || field === 'stop' ? field : '', opts);
      if (field === 'clear') {
        this.snapshot = [];
        this.appHistory = [];
        this.day = '';
        this.onClear();
      }
      if (this.mounted && output.journal) {
        this.onCapacity(output.journal.settings.capacity);
        this.applyPage(output.journal, true);
      }
    } catch {
      this.onToast('未能保存日志设置');
    } finally {
      this.busy = false;
      this.setTimer();
    }
  }

  private confirmClear(): void {
    this.getUIContext().showAlertDialog({
      title: '清空全部日志？', message: '同时清除其他来源和历史日志。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '清空', fontColor: $r('app.color.ui_error'), action: (): void => { this.set('clear'); } }
    });
  }

  private async copy(text: string): Promise<void> {
    if (!text) {
      return;
    }
    try {
      await copyProfileText(text);
      this.onToast('已复制');
    } catch {
      this.onToast('复制失败');
    }
  }

  private async saveView(): Promise<void> {
    if (this.exporting || !this.count) {
      return;
    }
    this.exporting = true;
    try {
      if (await saveTextFile(this.context(), this.source.items.map(logLine).join('\n'), 'Hiddify.log.txt')) {
        this.onToast('已保存日志');
      }
    } catch {
      this.onToast('未能保存日志');
    } finally {
      this.exporting = false;
    }
  }

  private async export(): Promise<void> {
    if (this.exporting) {
      return;
    }
    this.exporting = true;
    try {
      const report = await this.invoke('logArchive');
      if (this.mounted && report.archive && await saveReport(this.context(), report.archive)) {
        this.onToast('已保存诊断包');
      }
    } catch {
      this.onToast('未能保存诊断包');
    } finally {
      this.exporting = false;
    }
  }

  private clock(): string {
    return Math.floor(this.remaining / 60).toString().padStart(2, '0') + ':' +
      (this.remaining % 60).toString().padStart(2, '0');
  }
  @Builder
  sourceMenu() {
    Menu() {
      ForEach(SOURCES, (name: string, index: number) => {
        MenuItem({ content: name }).selected(this.group < 0 && this.prefs.source === index).selectIcon(true)
          .id('hdy-log-source-' + index).onClick((): void => {
            this.group = -1;
            this.set('source', index);
          })
      }, (name: string): string => name)
      ForEach(GROUPS, (name: string, index: number) => {
        MenuItem({ content: name }).selected(this.group === index).selectIcon(true)
          .id('hdy-log-group-' + index).onClick((): void => {
            this.group = index;
            this.filter();
          })
      }, (name: string): string => name)
    }
  }

  private dates(): string[] {
    const days: string[] = [''];
    let start = Number.MAX_SAFE_INTEGER;
    for (const row of this.snapshot) {
      if (row.at < start) {
        const date = new Date(Math.floor(row.at / 1000));
        days.push(eventDay(row.at));
        start = date.setHours(0, 0, 0, 0) * 1000;
      }
    }
    return days;
  }

  @Builder
  dayMenu() {
    Menu() {
      ForEach(this.dates(), (date: string) => {
        MenuItem({ content: date || '全部日期' }).selected(this.day === date).selectIcon(true)
          .id('hdy-log-day-' + (date || 'all')).onClick((): void => {
            this.day = date;
            this.filter();
          })
      }, (date: string): string => date || 'all')
    }
  }

  @Builder
  levelMenu() {
    Menu() {
      ForEach(LEVELS, (name: string, index: number) => {
        MenuItem({ content: index === 0 ? '全部级别' : name }).selected(this.prefs.level === index).selectIcon(true)
          .id('hdy-log-level-' + index).onClick((): void => { this.set('level', index); })
      }, (name: string): string => name)
    }
  }

  @Builder
  collectMenu() {
    Menu() {
      ForEach(LEVELS.slice(1), (name: string, index: number) => {
        MenuItem({ content: name }).selected(this.prefs.collect === index + 1).selectIcon(true)
          .id('hdy-log-collect-' + (index + 1)).onClick((): void => { this.set('collect', index + 1); })
      }, (name: string): string => name)
    }
  }

  @Builder
  logTools() {
    Column({ space: 6 }) {
      Row({ space: 5 }) {
        Text('容量').fontSize(14).fontColor($r('app.color.ui_secondary')).layoutWeight(1)
        ForEach(SIZES, (size: number) => {
          Button(size.toString()).id('hdy-log-size-' + size).height(42).fontSize(14)
            .padding({ left: 10, right: 10 })
            .backgroundColor(this.prefs.capacity === size ? $r('app.color.ui_selected') : Color.Transparent)
            .fontColor(this.prefs.capacity === size ? $r('app.color.ui_accent') : $r('app.color.ui_text'))
            .accessibilitySelected(this.prefs.capacity === size)
            .onClick((): void => { this.set('capacity', size); })
        }, (size: number): string => size.toString())
      }.width('100%')
      Row() {
        Text('核心记录级别').fontSize(14).fontColor($r('app.color.ui_secondary')).layoutWeight(1)
        Button(this.remaining > 0 ? 'TRACE' : LEVELS[this.prefs.collect]).height(44).fontSize(14)
          .fontColor($r('app.color.ui_accent')).backgroundColor(Color.Transparent)
          .id('hdy-log-collect').enabled(this.remaining === 0).bindMenu(this.collectMenu)
      }.width('100%')
      Button(this.remaining ? '停止跟踪  ' + this.clock() : '跟踪 10 分钟')
        .height(46).width('100%').fontSize(15).id('hdy-log-trace')
        .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
        .onClick((): void => { this.set(this.remaining > 0 ? 'stop' : 'trace'); })
      Row({ space: 6 }) {
        Button('复制所示').layoutWeight(1).height(44).fontSize(14).enabled(this.count > 0)
          .padding({ left: 3, right: 3 })
          .fontColor($r('app.color.ui_accent')).backgroundColor(Color.Transparent).id('hdy-log-copy')
          .onClick((): void => { this.copy(this.source.items.map(logLine).join('\n')); })
        Button('保存所示').layoutWeight(1).height(44).fontSize(14).enabled(this.count > 0 && !this.exporting)
          .padding({ left: 3, right: 3 }).id('hdy-log-save').backgroundColor(Color.Transparent)
          .fontColor($r('app.color.ui_accent')).onClick((): void => { this.saveView(); })
        Button('清空日志').layoutWeight(1).height(44).fontSize(14).padding({ left: 3, right: 3 })
          .fontColor($r('app.color.ui_error')).backgroundColor(Color.Transparent).id('hdy-log-clear')
          .onClick((): void => this.confirmClear())
      }.width('100%')
      Button(this.exporting ? '正在导出' : '导出诊断包').height(46).width('100%').fontSize(15)
        .id('hdy-log-export').enabled(!this.exporting)
        .fontColor($r('app.color.ui_control')).backgroundColor($r('app.color.ui_accent'))
        .onClick((): void => { this.export(); })
      Text('包含连接选项、全部留存的关键事件和近期脱敏日志，不受筛选条件影响。')
        .fontColor($r('app.color.ui_secondary')).fontSize(13).width('100%')
    }.width('100%').padding(14).enabled(!this.busy)
    .backgroundColor(this.surface ? Color.Transparent : $r('app.color.ui_surface')).systemMaterial(this.surface)
    .borderRadius(22).transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -8 })))
  }

  @Builder
  row(entry: SessionEvent) {
    Column({ space: 4 }) {
      Row({ space: 9 }) {
        Text(eventTime(entry.at)).fontSize(12).fontFamily('monospace').fontColor($r('app.color.ui_secondary'))
        Text(SOURCES[entry.source]).fontSize(12).fontColor($r('app.color.ui_secondary')).layoutWeight(1)
        Text(LEVELS[entry.level]).fontSize(12).fontWeight(FontWeight.Medium)
          .fontColor(entry.level >= 3 ? $r('app.color.ui_error') : $r('app.color.ui_accent'))
      }.width('100%')
      Text(entry.message).fontSize(15).width('100%').fontColor($r('app.color.ui_text'))
        .wordBreak(WordBreak.BREAK_ALL)
    }.width('100%').padding({ top: 9, bottom: 9 }).accessibilityGroup(true)
    .id('hdy-log-row-' + entry.source).onClick((): void => { this.copy(logLine(entry)); })
  }

  build() {
    Column({ space: 8 }) {
      Row({ space: 4 }) {
        Search({ placeholder: '搜索日志' }).id('hdy-log-search').height(46)
          .backgroundColor($r('app.color.ui_surface')).layoutWeight(1)
          .onChange((text: string): void => { this.query = text; this.filter(); })
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(this.paused ? $r('sys.symbol.play_fill') : $r('sys.symbol.pause_fill'))
            .fontSize('18vp').fontColor([$r('app.color.ui_secondary')])
        }.backgroundColor(Color.Transparent).width(44).height(44)
        .accessibilityText(this.paused ? '继续' : '暂停').id(this.paused ? 'hdy-log-resume' : 'hdy-log-pause')
        .onClick((): void => this.pause())
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.slider_horizontal_2')).fontSize('21vp')
            .fontColor([this.expanded || this.remaining > 0 ? $r('app.color.ui_accent') : $r('app.color.ui_secondary')])
        }.width(44).height(44).backgroundColor(Color.Transparent).id('hdy-log-options')
        .accessibilityText('日志设置和诊断').onClick((): void => {
          this.getUIContext().animateTo({ duration: 210, curve: Curve.EaseOut }, (): void => {
            this.expanded = !this.expanded;
          });
        })
      }.width('100%')
      Row({ space: 6 }) {
        Button((this.group < 0 ? SOURCES[this.prefs.source] : GROUPS[this.group]) + ' ▾').fontSize(14).height(42)
          .padding({ left: 8, right: 8 }).layoutWeight(1)
          .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
          .bindMenu(this.sourceMenu).id('hdy-log-source')
        Button((this.prefs.level === 0 ? '全部级别' : LEVELS[this.prefs.level]) + ' ▾').fontSize(14).height(42)
          .padding({ left: 8, right: 8 }).layoutWeight(1)
          .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
          .bindMenu(this.levelMenu).id('hdy-log-level')
        Button((this.day ? this.day.slice(5) : '全部日期') + ' ▾').fontSize(14).height(42)
          .padding({ left: 8, right: 8 }).layoutWeight(1)
          .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
          .bindMenu(this.dayMenu).id('hdy-log-day').accessibilityText(this.day || '全部日期')
        Text(this.remaining > 0 && !this.expanded ? this.clock() : this.count + ' 条').fontSize(13)
          .fontColor($r('app.color.ui_secondary')).textAlign(TextAlign.End).id('hdy-log-count')
      }.width('100%').enabled(!this.busy)
      List({ space: 6 }) {
        if (this.prefs.previous && exitDetails(this.prefs)) {
          ListItem() {
            Row() {
              Column({ space: 4 }) {
                Text(exitTitle(this.prefs.previous)).fontSize(15).fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.ui_text'))
                Text(exitDetails(this.prefs)).fontSize(14).fontColor($r('app.color.ui_secondary'))
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Button('知道了').fontSize(14).height(44).backgroundColor(Color.Transparent)
                .fontColor($r('app.color.ui_accent')).onClick((): void => { this.set('dismiss'); })
            }.width('100%').padding(8).backgroundColor($r('app.color.ui_surface')).borderRadius(16)
          }
        }
        if (this.expanded) {
          ListItem() {
            this.logTools()
          }
        }
        if (this.failure || !this.count) {
          ListItem() {
            Text(this.failure ? '暂时无法读取日志' : '没有匹配的日志')
              .fontColor($r('app.color.ui_secondary')).fontSize(15).textAlign(TextAlign.Center)
              .width('100%').padding(16)
          }
        }
        LazyForEach(this.source, (entry: SessionEvent) => {
          ListItem() {
            this.row(entry)
          }
        }, (item: SessionEvent): string => item.source + '-' + item.id)
      }.layoutWeight(1).width('100%').scrollBar(BarState.Off).cachedCount(5)
      if (this.connected) {
        Button('检查连接').id('hdy-recheck').width('100%').height(48).fontSize(16)
          .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
          .enabled(!this.paused).onClick((): void => this.onCheck())
      }
    }.width('100%').height('100%')
  }
}
