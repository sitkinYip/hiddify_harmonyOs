import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { webview } from '@kit.ArkWeb';
import core from 'libhiddify.so';
import { saveTextFile, shareTextFile } from '../profiles/ProfileOutput';
import { useEnglish } from '../settings/Experience';

interface ReportSnapshot {
  stage: string;
  percent: number;
  html?: string;
}

interface ReportResponse {
  code: number;
  report?: ReportSnapshot;
}

async function command(op: string, id: string, region: string = '', dir: string = ''): Promise<ReportResponse> {
  const request: Promise<string> = core.command(JSON.stringify({ op: op, id: id, query: region, dir: dir }));
  return JSON.parse(await request) as ReportResponse;
}

@Component
export struct HdyFilterNet {
  @Prop @Watch('modeChanged') idle: boolean;
  @Prop region: string;
  @StorageProp('hdyLanguage') private language: string = 'system';
  @State private running: boolean = false;
  @State private ready: boolean = false;
  @State private viewing: boolean = false;
  @State private busy: boolean = false;
  @State private message: string = '';
  @State private percent: number = 0;
  private html: string = '';
  private name: string = '';
  private job: string = '';
  private timer: number = -1;
  private viewer: webview.WebviewController = new webview.WebviewController();

  aboutToDisappear(): void {
    this.stop();
    this.html = '';
  }

  private text(zh: string, en: string): string {
    return useEnglish(this.language) ? en : zh;
  }

  private stageLabel(stage: string): string {
    switch (stage) {
      case 'region': return this.text('加载地区配置', 'Loading regional settings');
      case 'probes': return this.text('检测连接', 'Checking connectivity');
      case 'speedtest': return this.text('测量网速', 'Measuring speed');
      case 'analyze': return this.text('分析结果', 'Analyzing results');
      default: return this.text('准备检测', 'Preparing tests');
    }
  }

  private actionLabel(): string {
    if (this.running) {
      return this.text('停止检测', 'Stop');
    }
    return this.ready ? this.text('重新检测', 'Test again') : this.text('开始检测', 'Start test');
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private modeChanged(): void {
    if (!this.idle && this.running) {
      this.stop();
    }
  }

  private stop(): void {
    clearTimeout(this.timer);
    const id = this.job;
    this.job = '';
    this.running = false;
    this.message = '';
    if (id) {
      command('reportCancel', id).catch((): void => {});
    }
  }

  private async run(): Promise<void> {
    if (!this.idle || this.running || this.busy) {
      return;
    }
    const id = util.generateRandomUUID();
    this.job = id;
    this.html = '';
    this.ready = false;
    this.running = true;
    this.percent = 0;
    this.message = this.stageLabel('');
    try {
      const region = this.region === 'other' ? 'global' : this.region;
      const response = await command('reportStart', id, region, this.context().cacheDir + '/filternet');
      if (this.job !== id) {
        await command('reportCancel', id);
        return;
      }
      if (response.code !== 0) {
        this.stop();
        this.message = this.text('无法启动检测，请稍后重试', 'Could not start the test. Try again later.');
        return;
      }
      this.poll(id);
    } catch {
      this.failed(id);
    }
  }

  private failed(id: string): void {
    if (this.job === id) {
      this.stop();
      this.message = this.text('未生成报告，请检查网络后重试', 'No report generated. Check your connection and try again.');
    }
  }

  private async poll(id: string): Promise<void> {
    try {
      const response = await command('reportStatus', id);
      if (id !== this.job) {
        return;
      }
      const snapshot = response.report;
      if (response.code !== 0 || !snapshot || snapshot.stage === 'failed') {
        this.failed(id);
      } else if (snapshot.stage === 'done') {
        if (!snapshot.html) {
          this.failed(id);
          return;
        }
        this.html = snapshot.html;
        this.name = 'FilterNet-' + Date.now() + '.html';
        this.job = '';
        this.running = false;
        this.ready = true;
        this.message = '';
      } else {
        this.percent = snapshot.percent;
        this.message = this.stageLabel(snapshot.stage);
        this.timer = setTimeout((): void => { this.poll(id); }, 500);
      }
    } catch {
      this.failed(id);
    }
  }

  private async output(share: boolean): Promise<void> {
    if (!this.html || this.busy) {
      return;
    }
    this.busy = true;
    try {
      if (share) {
        await shareTextFile(this.context(), this.html, this.name);
      } else if (await saveTextFile(this.context(), this.html, this.name)) {
        this.message = this.text('报告已保存', 'Report saved');
      }
    } catch {
      this.message = share ? this.text('无法分享，请尝试保存文件', 'Could not share the report. Try saving it instead.') :
        this.text('未保存，请检查存储空间', 'Could not save the report. Check your free space.');
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column({ space: 14 }) {
      if (this.viewing) {
        Button(this.text('返回报告选项', 'Back to report options'))
          .height(44).backgroundColor(Color.Transparent).fontColor($r('app.color.ui_accent'))
          .onClick((): void => { this.viewing = false; })
        Web({ src: '', controller: this.viewer })
          .width('100%').layoutWeight(1).blockNetwork(true).fileAccess(false).domStorageAccess(false)
          .onControllerAttached((): void => {
            try {
              // HTML contains URL delimiters (e.g. CSS colors). Encode it as bytes to avoid truncation.
              const bytes = util.TextEncoder.create('utf-8').encodeInto(this.html);
              const encoded = new util.Base64Helper().encodeToStringSync(bytes);
              this.viewer.loadData(encoded, 'text/html', 'base64');
            } catch {
              this.viewing = false;
              this.message = this.text('预览失败，请保存后打开', 'Preview unavailable. Save the report to open it.');
            }
          })
      } else {
        Scroll() {
          Column({ space: 18 }) {
            Text(this.text('直接检测当前网络的 DNS、协议可用性和网速。检测服务会看到你的公网 IP，测速会消耗流量。',
              'Test DNS, protocol support and speed directly on this network. Test services see your public IP. Speed tests use data.'))
              .fontSize(15).fontColor($r('app.color.ui_secondary')).lineHeight(23).width('100%')
            if (!this.idle) {
              Text(this.text('断开连接后可开始检测', 'Disconnect before testing.'))
                .fontSize(15).fontColor($r('app.color.ui_text')).width('100%')
            }
            if (this.running) {
              Progress({ value: this.percent, total: 100, type: ProgressType.Linear })
                .color($r('app.color.ui_accent')).width('100%').animation({ duration: 300 })
            }
            if (this.message) {
              Text(this.message + (this.running ? '  ' + this.percent + '%' : '')).fontSize(15)
                .fontColor($r('app.color.ui_text')).width('100%').id('hdy-report-message')
            }
            if (this.ready) {
              Text(this.text('报告已隐藏公网 IP，分享前请检查网络信息。',
                'Your public IP is hidden. Review other network details before sharing.'))
                .fontSize(14).fontColor($r('app.color.ui_secondary')).width('100%')
              Button(this.text('打开报告', 'Open report')).backgroundColor($r('app.color.ui_accent'))
                .fontColor($r('app.color.ui_control')).width('100%').height(48).id('hdy-report-open')
                .onClick((): void => { this.viewing = true; })
              Row({ space: 12 }) {
                Button(this.text('保存文件', 'Save')).layoutWeight(1).height(44).id('hdy-report-save')
                  .buttonStyle(ButtonStyleMode.NORMAL).onClick((): void => { this.output(false); })
                Button(this.text('分享', 'Share')).layoutWeight(1).height(44).id('hdy-report-share')
                  .buttonStyle(ButtonStyleMode.NORMAL).onClick((): void => { this.output(true); })
              }.enabled(!this.busy)
            }
            Button(this.actionLabel())
              .id(this.running ? 'hdy-report-stop' : 'hdy-report-start')
              .width('100%').height(48).enabled(this.idle && !this.busy)
              .backgroundColor(this.ready || this.running ? $r('app.color.ui_container') : $r('app.color.ui_accent'))
              .fontColor(this.ready || this.running ? $r('app.color.ui_accent') : $r('app.color.ui_control'))
              .onClick((): void => {
                if (this.running) {
                  this.stop();
                } else {
                  this.run();
                }
              })
          }.width('100%').padding({ top: 12, bottom: 24 })
        }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
      }
    }.width('100%').height('100%')
  }
}
