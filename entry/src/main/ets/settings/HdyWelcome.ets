import { common } from '@kit.AbilityKit';
import { HdyChoice } from './SettingsWidgets';
import { ROUTE_REGIONS, ROUTE_NAMES } from './SettingsStore';
import { LICENSE_URL, PROJECT_URL } from './ReleaseInfo';
import { ChannelLinks, channelLinks, installedChannel } from './Distribution';
import { localRegion, openPage, useEnglish } from './Experience';

const COUNTRIES: string[] = ['Iran', 'China', 'Russia', 'Afghanistan', 'Indonesia', 'Türkiye', 'Brazil', 'Other'];

@Component
export struct HdyWelcome {
  @State private language: string = 'system';
  @State private region: string = localRegion();
  @State private saving: boolean = false;
  @State private picked: boolean = false;
  @State private error: string = '';
  onStart: (region: string, language: string) => Promise<boolean> =
    async (_region: string, _language: string): Promise<boolean> => false;

  private links: ChannelLinks = {};

  aboutToAppear(): void {
    this.links = channelLinks(installedChannel(this.getUIContext().getHostContext() as common.UIAbilityContext));
  }

  private text(zh: string, en: string): string {
    return useEnglish(this.language) ? en : zh;
  }

  private async open(url: string): Promise<void> {
    this.error = await openPage(this.getUIContext().getHostContext() as common.UIAbilityContext, url) ?
      '' : this.text('无法打开链接，请检查浏览器', 'Could not open the link. Check your browser.');
  }

  private async start(): Promise<void> {
    if (this.saving) {
      return;
    }
    this.saving = true;
    this.error = '';
    try {
      if (await this.onStart(this.region, this.language)) {
        return;
      }
    } catch {
      // Preserve the selection and allow retry.
    }
    this.error = this.text('无法保存设置，请重试', 'Could not save settings. Try again.');
    this.saving = false;
  }

  @Builder
  selection() {
    Menu() {
      ForEach(ROUTE_REGIONS, (key: string, index: number) => {
        MenuItem({ content: this.text(ROUTE_NAMES[index], COUNTRIES[index]) })
          .selected(this.region === key).selectIcon(true)
          .id('hdy-intro-region-' + key)
          .onClick((): void => {
            this.region = key;
            this.picked = true;
          })
      }, (key: string): string => key)
    }
  }

  @Builder
  link(zh: string, en: string, target: string) {
    Button(this.text(zh, en)).fontSize(14).fontWeight(FontWeight.Regular)
      .fontColor($r('app.color.ui_accent')).backgroundColor(Color.Transparent)
      .padding({ left: 10, right: 10 }).height(44)
      .onClick((): void => { this.open(target); })
  }

  build() {
    Column() {
      Scroll() {
        Column() {
          Image($r('app.media.hdy_logo')).width(76).height(76)
            .fillColor($r('app.color.ui_accent')).margin({ top: 44, bottom: 14 })
          Text('Hiddify').fontSize(30).fontWeight(FontWeight.Bold).fontColor($r('app.color.ui_text'))
          Column({ space: 12 }) {
            Text(this.text('语言', 'Language')).fontSize(15).fontColor($r('app.color.ui_secondary'))
            HdyChoice({ choice: this.language, options: ['system', 'zh', 'en'],
              labels: [this.text('跟随系统', 'System'), '简体中文', 'English'],
              onPick: (value: string): void => {
                this.language = value;
                if (!this.picked) {
                  this.region = value === 'zh' ? 'cn' : localRegion();
                }
              } })
            Text(this.text('直连地区', 'Direct routing region')).fontSize(15).fontColor($r('app.color.ui_secondary'))
              .margin({ top: 12 })
            Row({ space: 8 }) {
              Text(this.text(ROUTE_NAMES[ROUTE_REGIONS.indexOf(this.region)], COUNTRIES[ROUTE_REGIONS.indexOf(this.region)]))
                .layoutWeight(1).fontSize(17).fontColor($r('app.color.ui_text'))
              SymbolGlyph($r('sys.symbol.chevron_down')).fontSize('16vp').fontColor([$r('app.color.ui_secondary')])
            }.width('100%').constraintSize({ minHeight: 54 }).padding({ left: 18, right: 18 })
            .backgroundColor($r('app.color.ui_surface')).borderRadius(18).id('hdy-intro-region')
            .bindMenu(this.selection)
            Text(this.region === 'other' ?
              this.text('不按地区分流。直连 DNS 使用 1.1.1.1。', 'No regional bypass. Direct DNS uses 1.1.1.1.') :
              this.text('本地区域的流量直连，直连 DNS 使用', 'Local traffic bypasses the proxy. Direct DNS uses ') +
                (this.region === 'cn' ? ' AliDNS' : ' 1.1.1.1'))
              .fontSize(14).lineHeight(21).fontColor($r('app.color.ui_secondary'))
          }.width('100%').margin({ top: 40, bottom: 24 }).alignItems(HorizontalAlign.Start)
          Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Center }) {
            if (this.links.terms) {
              this.link('服务条款', 'Terms of service', this.links.terms ?? '')
            }
            if (this.links.privacy) {
              this.link('隐私政策', 'Privacy policy', this.links.privacy ?? '')
            }
            this.link('开源代码许可', 'Open source license', LICENSE_URL)
            this.link('鸿蒙版源码', 'HarmonyOS source', PROJECT_URL)
          }
          if (this.error) {
            Text(this.error).fontSize(14).fontColor($r('app.color.ui_error'))
          }
        }.width('100%').constraintSize({ maxWidth: 520 }).padding({ bottom: 14 })
      }.width('100%').layoutWeight(1).scrollBar(BarState.Off)
      Button(this.text('开始使用', 'Get started')).fontSize(17).height(52).width('100%')
        .constraintSize({ maxWidth: 520 }).enabled(!this.saving)
        .fontColor($r('app.color.ui_background')).backgroundColor($r('app.color.ui_accent'))
        .id('hdy-intro-start').onClick((): void => { this.start(); })
    }.width('100%').height('100%').padding({ left: 24, right: 24 })
    .backgroundColor($r('app.color.ui_background'))
  }
}
