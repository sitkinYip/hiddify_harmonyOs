import { common } from '@kit.AbilityKit';
import core from 'libhiddify.so';
import { copyProfileText } from '../profiles/ProfileOutput';
import { buildInfo, BuildInfo, openPage, useEnglish } from './Experience';
import { Channel, ChannelLinks, channelLinks, checkGallery, GalleryCheck, installedChannel, queryRelease } from './Distribution';
import { coreStamp, PROJECT_URL, UPSTREAM_URL, RELEASE_URL, LICENSE_URL,
  ReleaseInfo } from './ReleaseInfo';
import { HdySetting } from './SettingsWidgets';

interface CoreReply {
  code: number;
  document?: string;
}

export async function coreBuild(): Promise<string> {
  try {
    const task: Promise<string> = core.command('{"op":"coreVersion"}');
    const result = JSON.parse(await task) as CoreReply;
    return result.code === 0 ? coreStamp(result.document ?? '') : '';
  } catch {
    return '';
  }
}

export function versionText(app: BuildInfo, stamp: string): string {
  return 'Hiddify HarmonyOS ' + (app.version || '—') + ' (' + app.code + ')\n' +
    PROJECT_URL + ' · ' + (app.revision || '—') + '\nHiddify Core ' + (stamp.replace('@', ' · ') || '—');
}

@Component
export struct HdyAbout {
  @StorageProp('hdyLanguage') private language: string = 'system';
  @StorageLink('hdyAutoUpdate') private auto: boolean = false;
  @StorageLink('hdyBetaUpdate') private beta: boolean = false;
  @StorageLink('hdyIgnoredRelease') private ignored: string = '';
  @StorageLink('hdyReleaseResult') private result: string = '';
  @State private app: BuildInfo = { version: '', code: 0, revision: '' };
  @State private stamp: string = '';
  @State private working: boolean = false;
  @State private status: string = '';
  private channel: Channel = Channel.Unconfigured;
  private links: ChannelLinks = {};
  private active: boolean = false;
  isCurrent: () => boolean = (): boolean => false;
  onReport: () => void = (): void => {};

  aboutToAppear(): void {
    this.active = true;
    this.channel = installedChannel(this.context());
    this.links = channelLinks(this.channel);
    this.app = buildInfo(this.context());
    coreBuild().then((stamp: string): void => {
      if (this.active) {
        this.stamp = stamp;
      }
    });
  }

  aboutToDisappear(): void {
    this.active = false;
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private text(zh: string, en: string): string {
    return useEnglish(this.language) ? en : zh;
  }

  private show(message: string): void {
    if (this.active) {
      try {
        this.getUIContext().getPromptAction().showToast({ message: message });
      } catch {
        // An external browser can detach the calling window.
      }
    }
  }

  private async open(target: string): Promise<void> {
    if (!await openPage(this.context(), target)) {
      this.show(this.text('无法打开链接，请检查浏览器', 'Could not open link. Check your browser.'));
    }
  }

  private async copy(): Promise<void> {
    try {
      await copyProfileText(versionText(this.app, this.stamp || await coreBuild()));
      this.show(this.text('已复制版本信息', 'Build details copied'));
    } catch {
      this.show(this.text('复制失败', 'Could not copy'));
    }
  }

  private release(): ReleaseInfo {
    return JSON.parse(this.result) as ReleaseInfo;
  }

  private async check(): Promise<void> {
    if (this.working) {
      return;
    }
    this.working = true;
    this.status = '';
    try {
      if (this.channel === Channel.AppGallery) {
        const result = await checkGallery(this.channel, this.context(), (): boolean =>
          this.active && this.isCurrent() && AppStorage.get<boolean>('hdyVisible') === true);
        if (this.active && result !== GalleryCheck.DialogShown) {
          this.status = result === GalleryCheck.Current ?
            this.text('应用市场暂无新版', 'No newer version on AppGallery') :
            this.text('请在华为应用市场检查更新', 'Check for updates in AppGallery');
        }
        return;
      }
      const data = await queryRelease(this.channel, this.app.version, this.beta);
      if (!this.active) {
        return;
      }
      AppStorage.set<number>('hdyReleaseChecked', Date.now());
      this.result = data ? JSON.stringify(data) : '';
      this.status = data ? '' : this.text('暂时没有更新的鸿蒙版本', 'No newer HarmonyOS release found');
    } catch {
      if (this.active) {
        this.status = this.channel === Channel.AppGallery ?
          this.text('请在华为应用市场检查更新', 'Check for updates in AppGallery') :
          this.text('无法获取版本，请检查网络后重试', 'Could not check for updates. Check your connection and try again.');
      }
    } finally {
      if (this.active) {
        this.working = false;
      }
    }
  }

  @Builder
  commit(label: string, hash: string, repo: string) {
    Row({ space: 6 }) {
      Text(label).fontSize(14).fontColor($r('app.color.ui_secondary'))
      if (hash) {
        Button(hash.slice(0, 9) + (hash.endsWith('-dirty') ? '*' : ''))
          .height(44).fontSize(14).padding({ left: 6, right: 6 })
          .backgroundColor(Color.Transparent).fontColor($r('app.color.ui_accent'))
          .onClick((): void => { this.open(repo + '/tree/' + hash.split('-')[0]); })
      }
    }
  }

  @Builder
  update() {
    if (this.channel === Channel.AppTest) {
      if (this.links.testPage) {
        HdySetting({ label: this.text('在 AppTest 中查看更新', 'View updates in AppTest'),
          icon: $r('sys.symbol.arrow_clockwise'), onOpen: (): void => { this.open(this.links.testPage ?? ''); } })
          .id('hdy-version-apptest-link')
      } else {
        Text(this.text('请在 AppTest 中查看测试版更新', 'Check AppTest for beta updates'))
          .fontSize(14).fontColor($r('app.color.ui_secondary')).padding({ top: 8, bottom: 8 })
          .id('hdy-version-apptest')
      }
    } else if (this.channel === Channel.AppGallery) {
      HdySetting({ label: this.working ? this.text('正在检查…', 'Checking…') : this.text('检查更新', 'Check for updates'),
        icon: $r('sys.symbol.arrow_clockwise'), summary: this.status || this.text('华为应用市场', 'AppGallery'),
        onOpen: (): void => { this.check(); } }).enabled(!this.working).id('hdy-version-gallery')
    } else if (this.channel === Channel.Community) {
      this.communityUpdates()
    }
  }

  @Builder
  communityUpdates() {
    HdySetting({ label: this.working ? this.text('正在检查…', 'Checking…') : this.text('检查更新', 'Check for updates'),
      icon: $r('sys.symbol.arrow_clockwise'), summary: this.status || this.text('鸿蒙版 · GitHub Releases', 'HarmonyOS · GitHub Releases'),
      onOpen: (): void => { this.check(); } }).enabled(!this.working).id('hdy-version-check')
    if (this.result) {
      Column({ space: 10 }) {
        Text('Hiddify ' + this.release().tag).fontSize(18).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.ui_text')).id('hdy-release-tag')
        if (this.release().notes) {
          Text(this.release().notes).fontSize(14).fontColor($r('app.color.ui_secondary'))
        }
        Text(this.text('请用原签名覆盖安装鸿蒙版，卸载会丢失订阅。核对发布页后再更新。',
          'Verify the release and update in place with the same signing key. Uninstalling removes your profiles.'))
          .fontSize(14).fontColor($r('app.color.ui_text'))
        Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.End }) {
          Button(this.ignored === this.release().tag ? this.text('恢复提醒', 'Unskip') : this.text('跳过此版本', 'Skip version'))
            .height(44).fontSize(14).backgroundColor(Color.Transparent).fontColor($r('app.color.ui_accent'))
            .onClick((): void => {
              this.ignored = this.ignored === this.release().tag ? '' : this.release().tag;
              if (this.ignored) {
                this.result = '';
              }
            }).id('hdy-version-ignore')
          Button(this.text('查看发布页', 'View releases')).height(44).fontSize(14)
            .onClick((): void => { this.open(RELEASE_URL); })
        }
      }.width('100%').alignItems(HorizontalAlign.Start).padding(16)
        .backgroundColor($r('app.color.ui_surface')).borderRadius(18)
    }
    HdySetting({ label: this.text('测试版更新', 'Include pre-releases'), icon: $r('sys.symbol.wand_and_stars'),
      switchRow: true, checked: this.beta, onSwitch: (enabled: boolean): void => {
        this.beta = enabled;
        this.result = '';
        this.status = '';
        AppStorage.set<number>('hdyReleaseChecked', 0);
      } }).enabled(!this.working).id('hdy-version-beta')
    HdySetting({ label: this.text('自动检查更新', 'Check automatically'), icon: $r('sys.symbol.bell'),
      summary: this.text('启动或回到前台时，每天最多一次', 'On launch or resume, at most once a day'),
      switchRow: true, checked: this.auto, onSwitch: (enabled: boolean): void => {
        this.auto = enabled;
      } }).id('hdy-version-auto')
  }

  build() {
    Column() {
      Image($r('app.media.hdy_logo')).width(66).height(66).fillColor($r('app.color.ui_accent')).margin({ top: 12 })
      Text('Hiddify').fontSize(24).fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_text'))
        .margin({ top: 10, bottom: 8 })
      this.commit('HarmonyOS ' + this.app.version + ' (' + this.app.code + ')', this.app.revision, PROJECT_URL)
      // ArkUI evaluates primitive @Builder arguments when the child is
      // created. Bind the delayed native reply directly to reactive nodes.
      Row({ space: 6 }) {
        Text('Hiddify Core ' + (this.stamp.split('@')[0] || '—'))
          .fontSize(14).fontColor($r('app.color.ui_secondary')).id('hdy-core-version')
        if (this.stamp) {
          Button(this.stamp.split('@')[1].slice(0, 9)).height(44).fontSize(14).padding({ left: 6, right: 6 })
            .backgroundColor(Color.Transparent).fontColor($r('app.color.ui_accent'))
            .onClick((): void => { this.open('https://github.com/hiddify/hiddify-core/tree/' + this.stamp.split('@')[1]); })
        }
      }.height(44)
      if (this.app.revision.endsWith('-dirty')) {
        Text(this.text('* 包含本地改动', '* Includes local changes')).fontSize(12).fontColor($r('app.color.ui_secondary'))
      }
      Button(this.text('复制版本信息', 'Copy build details')).height(44).fontSize(14)
        .fontColor($r('app.color.ui_accent')).backgroundColor(Color.Transparent)
        .onClick((): void => { this.copy(); }).id('hdy-version-copy')
      this.update()
      Divider().color($r('app.color.ui_divider')).margin({ top: 10, bottom: 10 })
      HdySetting({ label: this.text('反馈问题', 'Report a problem'), icon: $r('sys.symbol.paperplane'),
        onOpen: this.onReport }).id('hdy-about-report')
      HdySetting({ label: this.text('鸿蒙版源码', 'HarmonyOS source'), icon: $r('sys.symbol.link'),
        onOpen: (): void => { this.open(PROJECT_URL); } })
      HdySetting({ label: this.text('Hiddify 原版源码', 'Hiddify source'), icon: $r('sys.symbol.link'),
        onOpen: (): void => { this.open(UPSTREAM_URL); } })
      if (this.links.terms) {
        HdySetting({ label: this.text('服务条款', 'Terms of service'), icon: $r('sys.symbol.doc_text'),
          onOpen: (): void => { this.open(this.links.terms ?? ''); } })
      }
      if (this.links.privacy) {
        HdySetting({ label: this.text('隐私政策', 'Privacy policy'), icon: $r('sys.symbol.lock_shield'),
          onOpen: (): void => { this.open(this.links.privacy ?? ''); } })
      }
      HdySetting({ label: this.text('开源代码许可', 'Open source license'), icon: $r('sys.symbol.doc_text'),
        onOpen: (): void => { this.open(LICENSE_URL); } })
    }.width('100%')
  }
}
