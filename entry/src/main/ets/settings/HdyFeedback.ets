import { common } from '@kit.AbilityKit';
import core from 'libhiddify.so';
import { saveTextFile, copyProfileText, shareTextFile } from '../profiles/ProfileOutput';
import { LEVELS, LogPage, LogReply } from '../profiles/Journal';
import { buildInfo, openPage, useEnglish } from './Experience';
import { cleanDescription } from './ReleaseInfo';
import { Channel, channelLinks, installedChannel } from './Distribution';
import { coreBuild, versionText } from './HdyAbout';
import { HdySetting, HdyChoice } from './SettingsWidgets';

@Component
export struct HdyFeedback {
  @StorageProp('hdyLanguage') private language: string = 'system';
  @StorageProp('hdyVisible') @Watch('resume') private foreground: boolean = true;
  @State private description: string = '';
  @State private minutes: string = '10';
  @State private remaining: number = 0;
  @State private preview: string = '';
  @State private busy: boolean = false;
  @State private error: string = '';
  private active: boolean = false;
  private channel: Channel = Channel.Unconfigured;
  private timer: number = -1;
  private until: number = 0;
  onLogs?: () => void;

  aboutToAppear(): void {
    this.active = true;
    this.channel = installedChannel(this.context());
    this.resume();
  }

  aboutToDisappear(): void {
    this.active = false;
    clearTimeout(this.timer);
  }

  private text(zh: string, en: string): string {
    return useEnglish(this.language) ? en : zh;
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private resume(): void {
    clearTimeout(this.timer);
    if (this.active && this.foreground && !this.busy) {
      this.capture('');
    }
  }

  private tick(): void {
    clearTimeout(this.timer);
    this.remaining = Math.max(0, Math.ceil((this.until - Date.now()) / 1000));
    if (this.remaining && this.active && this.foreground) {
      this.timer = setTimeout((): void => this.tick(), 1000);
    }
  }

  private async journal(action: string, previous?: LogPage): Promise<LogPage> {
    const request: Promise<string> = core.command(JSON.stringify({
      op: action ? 'logSet' : 'logGet', dir: this.context().filesDir, query: action,
      settings: previous ? JSON.stringify(previous.settings) : '', limit: Number(this.minutes)
    }));
    const reply = JSON.parse(await request) as LogReply;
    if (reply.code !== 0 || !reply.journal) {
      throw new Error('journal');
    }
    return reply.journal;
  }

  private async capture(action: string): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.error = '';
    try {
      let report = await this.journal('');
      if (action === 'trace' || action === 'stop') {
        report = await this.journal(action, report);
      }
      if (!this.active) {
        return;
      }
      this.until = report.settings.until;
      this.tick();
      if (action === 'preview') {
        const counts: number[] = LEVELS.map((): number => 0);
        for (const row of report.rows ?? []) {
          if (Number.isInteger(row.level) && row.level >= 0 && row.level < counts.length) {
            counts[row.level]++;
          }
        }
        // Only fixed build identifiers and numeric counters. Never append
        // raw rows, profile or node names, addresses or settings JSON.
        const info = versionText(buildInfo(this.context()), await coreBuild());
        if (this.active) {
          this.preview = [info, cleanDescription(this.description), 'Core · ' +
            LEVELS.map((level: string, i: number): string => level + ' ' + counts[i]).join('  ')].filter(
              (s: string): boolean => s.length > 0).join('\n\n');
        }
      }
    } catch {
      if (this.active) {
        this.error = this.text('无法读取诊断信息，请重试', 'Could not read diagnostics. Try again.');
      }
    } finally {
      if (this.active) {
        this.busy = false;
      }
    }
  }

  private async output(kind: string): Promise<void> {
    if (this.busy || !this.preview) {
      return;
    }
    this.busy = true;
    this.error = '';
    try {
      const name = 'Hiddify-feedback.txt';
      const ctx = this.context();
      let done = '';
      if (kind === 'copy') {
        await copyProfileText(this.preview);
        done = this.text('已复制', 'Copied');
      } else if (kind === 'save') {
        if (await saveTextFile(ctx, this.preview, name)) {
          done = this.text('已保存', 'Saved');
        }
      } else if (kind === 'feedback') {
        const target = channelLinks(this.channel).feedback;
        if (!target || !await openPage(ctx, target)) {
          throw new Error('browser');
        }
      } else if (kind === 'share') {
        await shareTextFile(ctx, this.preview, name);
      }
      if (done && this.active) {
        this.getUIContext().getPromptAction().showToast({ message: done });
      }
    } catch {
      if (this.active) {
        this.error = this.text('操作失败，可改用复制或保存', 'Could not complete action. Try copying or saving.');
      }
    } finally {
      if (this.active) {
        this.busy = false;
        this.tick();
      }
    }
  }

  build() {
    Column({ space: 12 }) {
      if (!this.preview) {
        TextArea({ text: this.description,
          placeholder: this.text('发生了什么？请勿填写链接或密码', 'What happened? Omit passwords and links.') })
          .height(134).fontSize(16).maxLength(1200).backgroundColor($r('app.color.ui_surface'))
          .onChange((value: string): void => { this.description = value; }).id('hdy-feedback-input')
        Text(this.text('详细跟踪', 'Detailed logging')).fontSize(15).fontColor($r('app.color.ui_secondary'))
        if (!this.remaining) {
          HdyChoice({ options: ['1', '5', '10'], choice: this.minutes,
            labels: useEnglish(this.language) ? ['1 min', '5 min', '10 min'] : ['1 分钟', '5 分钟', '10 分钟'],
            onPick: (value: string): void => { this.minutes = value; } })
        }
        Button(this.remaining ? this.text('停止跟踪', 'Stop logging') + ' · ' + this.remaining + 's' :
          this.text('开始跟踪', 'Start logging')).width('100%').height(46)
          .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_surface')).enabled(!this.busy)
          .onClick((): void => { this.capture(this.remaining ? 'stop' : 'trace'); }).id('hdy-feedback-trace')
        HdySetting({ label: this.text('查看日志和诊断包', 'View logs and diagnostic archive'),
          icon: $r('sys.symbol.doc_text_badge_clock'), onOpen: (): void => { this.onLogs?.(); } })
        Button(this.text('预览反馈内容', 'Preview report')).width('100%').height(48).enabled(!this.busy)
          .onClick((): void => { this.capture('preview'); }).id('hdy-feedback-preview')
      } else {
        Text(this.text('仅分享以下内容，请确认没有敏感信息。', 'Only this text will be shared. Check it for private information.'))
          .fontSize(14).fontColor($r('app.color.ui_secondary'))
        Text(this.preview).fontSize(14).fontColor($r('app.color.ui_text')).width('100%')
          .padding(16).borderRadius(16).backgroundColor($r('app.color.ui_surface')).id('hdy-feedback-content')
        Button(this.text('编辑描述', 'Edit description')).backgroundColor(Color.Transparent)
          .fontColor($r('app.color.ui_accent')).height(44).onClick((): void => { this.preview = ''; })
        Row({ space: 8 }) {
          Button(this.text('复制', 'Copy')).layoutWeight(1).height(46)
            .onClick((): void => { this.output('copy'); })
          Button(this.text('保存', 'Save')).layoutWeight(1).height(46)
            .onClick((): void => { this.output('save'); })
          Button(this.text('分享', 'Share')).layoutWeight(1).height(46)
            .onClick((): void => { this.output('share'); })
        }.width('100%').enabled(!this.busy)
        if (channelLinks(this.channel).feedback) {
          HdySetting({ label: this.channel === Channel.Community ?
            this.text('打开鸿蒙版 GitHub Issues', 'Open HarmonyOS GitHub Issues') :
            this.text('打开反馈页面', 'Open feedback page'),
            summary: this.channel === Channel.Community ?
              this.text('请手动粘贴报告，提交后内容公开', 'Paste the report manually. Submitted issues are public.') :
              this.text('请手动粘贴报告', 'Paste the report manually'),
            icon: $r('sys.symbol.link'), onOpen: (): void => { this.output('feedback'); } })
            .id('hdy-feedback-page')
        } else if (this.channel === Channel.AppTest) {
          Text(this.text('请在 AppTest 中选择 Hiddify 并提交反馈', 'Select Hiddify in AppTest to send feedback'))
            .fontSize(14).fontColor($r('app.color.ui_secondary')).id('hdy-feedback-apptest')
        }
      }
      if (this.error) {
        Text(this.error).fontSize(14).fontColor($r('app.color.ui_error'))
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding({ top: 12 })
  }
}
