import { common } from '@kit.AbilityKit';
import { AppSettings, copySettings, RULE_UPDATE_INTERVALS } from './SettingsStore';
import { emptyStatus, isUpdating, libraryStatus, LIBRARY_UPDATED, RuleStatus, updateLibrary } from './BuiltinRules';
import { autoLibraries, registeredWork } from './RuleSchedule';

const PERIODS: SelectOption[] = [
  { value: '关闭' }, { value: '每天' }, { value: '每 5 天' }, { value: '每 7 天' }, { value: '每 30 天' }
];

function dateLabel(timestamp: number): string {
  const time = new Date(timestamp);
  return (time.getMonth() + 1) + ' 月 ' + time.getDate() + ' 日 ' +
    time.getHours().toString().padStart(2, '0') + ':' + time.getMinutes().toString().padStart(2, '0');
}

@Component
export struct HdyRuleLibraryEditor {
  @Prop config: AppSettings;
  onSave: (data: AppSettings) => Promise<boolean> = async (): Promise<boolean> => false;
  onRulesUpdated?: () => void;
  @State private china: RuleStatus = emptyStatus();
  @State private ads: RuleStatus = emptyStatus();
  @State private current: string = '';
  @State private saving: boolean = false;
  @State private issue: string = '';
  @State private scheduled: boolean = true;
  private closed: boolean = false;
  private refreshTimer: number = -1;

  aboutToAppear(): void {
    this.read();
  }

  aboutToDisappear(): void {
    this.closed = true;
    clearTimeout(this.refreshTimer);
  }

  private context(): common.Context {
    return this.getUIContext().getHostContext() as common.Context;
  }

  private async read(): Promise<void> {
    if (this.closed) {
      return;
    }
    clearTimeout(this.refreshTimer);
    try {
      const ctx = this.context();
      const cn = await libraryStatus(ctx, 'cn');
      const ads = await libraryStatus(ctx, 'ads');
      const scheduled = !autoLibraries(this.config) || !!await registeredWork();
      if (!this.closed) {
        this.china = cn;
        this.ads = ads;
        this.scheduled = scheduled;
      }
    } catch {
      this.issue = '无法读取规则库状态';
    }
    if (!this.closed && !this.current) {
      // A timed update may run while this page is open, in a different process.
      const busy = isUpdating(this.china, Date.now()) || isUpdating(this.ads, Date.now());
      clearTimeout(this.refreshTimer);
      this.refreshTimer = setTimeout((): void => { this.read(); }, busy ? 1500 : 12000);
    }
  }

  private async schedule(i: number): Promise<void> {
    if (this.saving || i < 0 || i >= PERIODS.length) {
      return;
    }
    this.saving = true;
    const next = copySettings(this.config);
    next.ruleUpdateHours = RULE_UPDATE_INTERVALS[i];
    try {
      if (await this.onSave(next)) {
        this.issue = '';
        await this.read();
      }
    } catch {
      this.issue = '无法保存更新周期';
    } finally {
      this.saving = false;
    }
  }

  private status(group: string): RuleStatus {
    return group === 'cn' ? this.china : this.ads;
  }

  private pending(group: string): boolean {
    return this.current === group || isUpdating(this.status(group), Date.now());
  }

  private async updateOne(ctx: common.Context, key: string): Promise<string> {
    this.current = key;
    try {
      return await updateLibrary(ctx, key);
    } catch (reason) {
      if (!this.closed) {
        this.issue = (reason as Error).message || '更新失败，请重试';
      }
      return '更新失败';
    } finally {
      await this.read();
    }
  }

  private async update(group: string): Promise<void> {
    if (this.current || this.saving || this.closed) {
      return;
    }
    const ctx = this.context();
    this.issue = '';
    clearTimeout(this.refreshTimer);
    const messages: string[] = [];
    let changed = false;
    try {
      for (const key of group === 'all' ? ['cn', 'ads'] : [group]) {
        const result = await this.updateOne(ctx, key);
        changed = changed || result === LIBRARY_UPDATED;
        messages.push((key === 'cn' ? '国内直连' : '广告拦截') + result);
      }
    } finally {
      this.current = '';
      await this.read();
    }
    // The editor may have gone away during the download. Never write back
    // a stale snapshot of settings just to apply a newer rule generation.
    if (changed) {
      this.onRulesUpdated?.();
    }
    if (!this.closed) {
      try {
        this.getUIContext().getPromptAction().showToast({ message: messages.join('，') });
      } catch {
        // The sheet may have closed. The result is also persisted per row.
      }
    }
  }

  private period(): number {
    return Math.max(0, RULE_UPDATE_INTERVALS.indexOf(this.config.ruleUpdateHours ?? 120));
  }

  @Builder
  library(group: string, title: string) {
    Row({ space: 12 }) {
      Column({ space: 5 }) {
        Text(title).fontSize(17).fontColor($r('app.color.ui_text')).fontWeight(FontWeight.Medium)
        Text(this.status(group).checked ? '上次检查 ' + dateLabel(this.status(group).checked) : '随包版本')
          .fontSize(13).fontColor($r('app.color.ui_secondary'))
        if (this.status(group).failure && !this.pending(group)) {
          Text(this.status(group).failure).fontSize(13).fontColor($r('app.color.ui_error'))
        }
      }
      .alignItems(HorizontalAlign.Start).layoutWeight(1)
      Button({ type: ButtonType.Circle }) {
        if (this.pending(group)) {
          LoadingProgress().width(22).height(22).color($r('app.color.ui_accent'))
        } else {
          SymbolGlyph($r('sys.symbol.arrow_clockwise')).fontSize('20vp').fontColor([$r('app.color.ui_accent')])
        }
      }
      .id('hdy-library-' + group).width(46).height(46)
      .accessibilityText((this.pending(group) ? '正在更新' : '更新') + title + '规则库')
      .backgroundColor($r('app.color.ui_container'))
      .enabled(!this.current && !this.pending(group) && !this.saving)
      .onClick((): void => { this.update(group); })
    }
    .width('100%').padding({ top: 14, bottom: 14, left: 4, right: 4 })
  }

  build() {
    Column() {
      this.library('cn', '国内直连')
      this.library('ads', '广告拦截')
      Divider().color($r('app.color.ui_divider')).margin({ top: 10, bottom: 10 })
      Row({ space: 10 }) {
        Text('自动更新').fontColor($r('app.color.ui_text')).fontSize(17).layoutWeight(1)
        Select(PERIODS)
          .id('hdy-library-period')
          .selected(this.period()).value(PERIODS[this.period()].value)
          .constraintSize({ minHeight: 44, maxWidth: '55%' })
          .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_surface'))
          .enabled(!this.saving && !this.current)
          .onSelect((index: number): void => { this.schedule(index); })
      }
      .width('100%').padding({ left: 4, right: 4 }).constraintSize({ minHeight: 60 })
      if (this.config.ruleUpdateHours !== 0) {
        Text(this.scheduled ? '只自动更新已开启的规则库。后台执行时间由系统安排。' :
          '系统暂未安排后台任务，将在应用回到前台时检查更新。')
          .fontSize(13).fontColor($r('app.color.ui_secondary')).margin({ left: 4, right: 4, top: 2 })
      }
      if (this.issue && this.issue !== this.china.failure && this.issue !== this.ads.failure) {
        Text(this.issue).fontSize(14).fontColor($r('app.color.ui_error')).margin({ top: 12, left: 4 })
      }
      Button(this.current ? '正在更新…' : '全部更新').height(48).width('100%').id('hdy-library-all')
        .fontColor($r('app.color.ui_control')).backgroundColor($r('app.color.ui_accent'))
        .enabled(!this.saving && !this.pending('cn') && !this.pending('ads'))
        .margin({ top: 24 }).onClick((): void => { this.update('all'); })
    }
    .width('100%').alignItems(HorizontalAlign.Start)
  }
}
