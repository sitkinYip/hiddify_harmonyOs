import { BusinessError } from '@kit.BasicServicesKit';
import { http } from '@kit.NetworkKit';
import { catalogOptions, catalogProvider, FreeEntry, freeProfiles, reviewedEntry } from '../profiles/FreeProfiles';
import { disclosure, PSIPHON_PRIVACY, PSIPHON_TERMS, WARP_PRIVACY, WARP_TERMS } from '../settings/ChainProvider';
import { FREE_CATALOG, publicUrls } from '../profiles/PublicGithub';
import { actionLabel } from './HdyActions';

@Component
export struct HdyImportOptions {
  @Prop busy: boolean;
  @Prop region: string = 'cn';
  onAction: (item: string) => void = (): void => {};
  onPaste: (result: PasteButtonOnClickResult, code: number) => void = (): void => {};
  onFree: (item: FreeEntry) => void = (): void => {};
  onExpand: (expanded: boolean) => void = (): void => {};
  @State private expanded: boolean = false;
  @State private loading: boolean = false;
  @State private error: string = '';
  @State private entries: FreeEntry[] = [];
  @State private pending: number = -1;
  private request?: http.HttpRequest;
  private gone: boolean = false;
  @State private source: string = '';

  aboutToDisappear(): void {
    this.gone = true;
    this.request?.destroy();
    this.request = undefined;
  }

  private showCatalog(content: string, url: string): void {
    const entries = freeProfiles(content, this.region);
    this.entries = entries;
    this.source = url.split('/')[2];
    this.error = entries.length ? '' : '当前地区暂无免费配置';
    this.loading = false;
  }

  private async load(): Promise<void> {
    if (this.loading || this.entries.length) {
      return;
    }
    this.loading = true;
    this.error = '';
    for (const url of publicUrls(FREE_CATALOG, AppStorage.get<string>('hdyGithubMirror') ?? '')) {
      if (this.gone) {
        return;
      }
      try {
        this.request = http.createHttp();
        const response = await this.request.request(url, {
          method: http.RequestMethod.GET, maxLimit: 512 * 1024, connectTimeout: 7000, readTimeout: 10000,
          maxRedirects: 0, usingCache: false, expectDataType: http.HttpDataType.STRING
        });
        if (response.responseCode === 200 && typeof response.result === 'string' && !this.gone) {
          this.showCatalog(response.result, url);
          return;
        }
      } catch {
        // Continue with public sources only. Never fetch a profile before consent.
      } finally {
        this.request?.destroy();
        this.request = undefined;
      }
    }
    if (!this.gone) {
      this.error = '无法加载免费配置，请检查网络';
      this.loading = false;
    }
  }

  private accept(item: FreeEntry, provider: string): void {
    if (this.gone || this.busy || !this.expanded) {
      return;
    }
    const reviewed = reviewedEntry(item, provider);
    if (reviewed) {
      this.pending = -1;
      this.onFree(reviewed);
    }
  }

  private review(item: FreeEntry, index: number): void {
    const provider = catalogProvider(item.features);
    const options = catalogOptions(item.features);
    this.getUIContext().showAlertDialog({
      title: item.title,
      message: '目录来自 ' + this.source + '。从 ' + item.origin + ' 添加，每 12 小时更新。' +
        (options ? '\n此配置将启用' + options + '，手动设置优先。' : '') +
        '\n连接后，流量会经过第三方服务器。' + (item.consent ? '\n\n' + item.consent : ''),
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: provider ? '继续' : '同意并添加', action: (): void => {
        if (provider) {
          if (!this.gone && this.expanded) {
            this.pending = index;
          }
        } else {
          this.accept(item, '');
        }
      } }
    });
  }

  @Builder
  providerReview(item: FreeEntry, provider: string) {
    Scroll() {
      Column({ space: 14 }) {
        Text(provider === 'warp' ? '使用 Cloudflare WARP？' : '使用 Psiphon？')
          .fontSize(19).fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_text'))
        Text(disclosure(provider)).fontSize(15).lineHeight(23).fontColor($r('app.color.ui_secondary'))
        Row({ space: 24 }) {
          Hyperlink(provider === 'warp' ? WARP_TERMS : PSIPHON_TERMS, '服务条款')
            .color($r('app.color.ui_accent')).constraintSize({ minHeight: 44 }).id('hdy-free-terms')
          Hyperlink(provider === 'warp' ? WARP_PRIVACY : PSIPHON_PRIVACY, '隐私政策')
            .color($r('app.color.ui_accent')).constraintSize({ minHeight: 44 }).id('hdy-free-privacy')
        }
        Text('同意后，仅为这份订阅启用该服务。可在订阅详情中关闭。')
          .fontSize(14).fontColor($r('app.color.ui_secondary'))
        Button('同意条款和隐私政策并添加').width('100%').height(48).fontSize(15)
          .backgroundColor($r('app.color.ui_accent')).fontColor($r('app.color.ui_control'))
          .id('hdy-free-consent').enabled(!this.busy)
          .onClick((): void => this.accept(item, provider))
        Button('取消').width('100%').height(44).backgroundColor(Color.Transparent)
          .fontColor($r('app.color.ui_accent')).id('hdy-free-cancel')
          .onClick((): void => { this.pending = -1; })
      }.alignItems(HorizontalAlign.Start).width('100%').padding({ top: 8, bottom: 12 })
    }.width('100%').layoutWeight(1).scrollBar(BarState.Off)
      .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 8 })))
  }

  @Builder
  tile(key: string, title: string, icon: Resource) {
    Button({ type: ButtonType.Normal }) {
      Column({ space: 6 }) {
        SymbolGlyph(icon).fontSize('25vp').fontColor([$r('app.color.ui_accent')])
        Text(title).fontSize(14).maxLines(1).maxFontScale(1.35).fontColor($r('app.color.ui_accent'))
      }
    }
    .layoutWeight(1).height(78).borderRadius(18)
    .id('hdy-add-' + key).enabled(!this.busy)
    .backgroundColor($r('app.color.ui_container'))
    .onClick((): void => this.onAction(key))
  }

  build() {
    Column({ space: 12 }) {
      Row({ space: 9 }) {
        Column() {
          PasteButton({ icon: PasteIconStyle.LINES, text: PasteDescription.PASTE, buttonType: ButtonType.Normal })
            .layoutDirection(SecurityComponentLayoutDirection.VERTICAL)
            .iconSize(24).fontSize(14).textIconSpace(6)
            .iconColor($r('app.color.ui_accent')).fontColor($r('app.color.ui_accent'))
            .backgroundColor($r('app.color.ui_container')).borderRadius(18)
            .width('100%').height(78).padding(5).enabled(!this.busy)
            .onClick((_event: ClickEvent, result: PasteButtonOnClickResult, error?: BusinessError<void>): void => {
              this.onPaste(result, error?.code ?? 0);
            })
        }
        .layoutWeight(1)
        this.tile('file', '文件', $r('sys.symbol.doc_text'))
        this.tile('scan', '扫码', $r('sys.symbol.qrcode'))
        this.tile('manual', '手动', $r('sys.symbol.plus'))
      }
      .width('100%')
      Row({ space: 8 }) {
        Text('免费').fontSize(15).maxFontScale(1.3).maxLines(1).fontColor($r('app.color.ui_text'))
        Toggle({ type: ToggleType.Switch, isOn: this.expanded })
          .id('hdy-free-toggle').selectedColor($r('app.color.ui_accent'))
          .accessibilityText('免费配置')
          .onChange((next: boolean): void => {
            this.expanded = next;
            this.pending = -1;
            this.onExpand(next);
            if (next) {
              this.load();
            }
          })
        Blank()
        Button({ type: ButtonType.Capsule }) {
          actionLabel($r('sys.symbol.picture'), '相册', $r('app.color.ui_accent'), true)
        }
        .id('hdy-add-album').accessibilityText('从相册识别二维码')
        .width(84).height(44).backgroundColor($r('app.color.ui_surface'))
        .enabled(!this.busy).onClick((): void => this.onAction('album'))
        Button({ type: ButtonType.Capsule }) {
          actionLabel($r('sys.symbol.questionmark_circle'), '帮助', $r('app.color.ui_accent'), true)
        }
        .id('hdy-add-help').accessibilityText('添加配置帮助')
        .width(84).height(44).backgroundColor($r('app.color.ui_surface'))
        .enabled(!this.busy)
        .onClick((): void => {
          this.getUIContext().showAlertDialog({
            title: '添加配置文件',
            message: '从服务商获取订阅链接或二维码。可粘贴链接、扫描二维码、从相册识别，或从文件导入配置。只添加你信任的来源。',
            confirm: { value: '知道了', action: (): void => {} }
          })
        })
      }
      .width('100%')
      if (this.expanded) {
        if (this.pending >= 0 && this.pending < this.entries.length) {
          this.providerReview(this.entries[this.pending], catalogProvider(this.entries[this.pending].features))
        } else if (this.loading) {
          LoadingProgress().width(30).height(30).color($r('app.color.ui_accent'))
        } else if (this.error) {
          Text(this.error).fontSize(14).fontColor($r('app.color.ui_secondary'))
          Button('重试').height(44).id('hdy-free-retry').backgroundColor($r('app.color.ui_container'))
            .fontColor($r('app.color.ui_accent')).onClick((): void => { this.load(); })
        } else {
          List({ space: 8 }) {
            ForEach(this.entries, (item: FreeEntry, index: number) => {
              ListItem() {
                Row() {
                  Column({ space: 4 }) {
                    Text(item.title).fontSize(16).fontColor($r('app.color.ui_text')).maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    if (item.description || item.features.length) {
                      Text(catalogOptions(item.features) || item.description).fontSize(13)
                        .fontColor($r('app.color.ui_secondary')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                  }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                  SymbolGlyph($r('sys.symbol.plus_circle')).fontSize('21vp').fontColor([$r('app.color.ui_accent')])
                }
                .width('100%').padding(16).borderRadius(14).backgroundColor($r('app.color.ui_surface'))
                .onClick((): void => this.review(item, index))
              }
            }, (item: FreeEntry, index: number): string => index.toString() + '-' + item.title)
          }
          .width('100%').layoutWeight(1).scrollBar(BarState.Off)
        }
      }
    }
    .width('100%').height('100%')
  }
}
