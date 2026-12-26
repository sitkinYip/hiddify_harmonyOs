import { BusinessError } from '@kit.BasicServicesKit';
import { http } from '@kit.NetworkKit';
import { i18n } from '@kit.LocalizationKit';
import { actionLabel } from './HdyActions';

interface LocalText {
  zh?: string;
  en: string;
}

interface FreeEntry {
  region: string[];
  title: LocalText;
  consent: LocalText;
  sublink: string;
  needed_features?: string[];
}

interface Catalog {
  profiles: FreeEntry[];
}

const CATALOG = 'https://raw.githubusercontent.com/hiddify/hiddify-app/refs/heads/main/test.configs/free_configs';

@Component
export struct HdyImportOptions {
  @Prop busy: boolean;
  onAction: (item: string) => void = (): void => {};
  onPaste: (result: PasteButtonOnClickResult, code: number) => void = (): void => {};
  onFree: (text: string, name: string) => void = (): void => {};
  onExpand: (expanded: boolean) => void = (): void => {};
  @State private expanded: boolean = false;
  @State private loading: boolean = false;
  @State private error: string = '';
  @State private entries: FreeEntry[] = [];
  private request?: http.HttpRequest;

  aboutToDisappear(): void {
    this.request?.destroy();
    this.request = undefined;
  }

  private async load(): Promise<void> {
    if (this.loading || this.entries.length) {
      return;
    }
    const request = http.createHttp();
    this.request = request;
    this.loading = true;
    this.error = '';
    try {
      const response = await request.request(CATALOG, {
        method: http.RequestMethod.GET, maxLimit: 512 * 1024, connectTimeout: 8000, readTimeout: 10000,
        expectDataType: http.HttpDataType.STRING
      });
      if (response.responseCode !== 200 || typeof response.result !== 'string') {
        throw new Error();
      }
      const region = i18n.System.getSystemRegion().toLowerCase();
      const items = (JSON.parse(response.result) as Catalog).profiles;
      this.entries = items.filter((item: FreeEntry): boolean =>
        !!item.title?.en && !!item.sublink && /^https:\/\/[^\s]+$/i.test(item.sublink) &&
        !item.needed_features?.length && Array.isArray(item.region) &&
        (!item.region.length || item.region.some((r: string): boolean => r.toLowerCase() === region)));
      if (!this.entries.length) {
        this.error = '当前地区暂无免费配置';
      }
    } catch {
      this.error = '无法加载免费配置，请稍后重试';
    } finally {
      if (this.request === request) {
        request.destroy();
        this.request = undefined;
        this.loading = false;
      }
    }
  }

  private review(item: FreeEntry): void {
    const title = item.title.zh || item.title.en;
    this.getUIContext().showAlertDialog({
      title: title,
      message: item.consent?.zh || item.consent?.en || '该配置由第三方提供。连接后，流量会经过其服务器。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '继续', action: (): void => this.onFree(item.sublink, title) }
    });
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
        if (this.loading) {
          LoadingProgress().width(30).height(30).color($r('app.color.ui_accent'))
        } else if (this.error) {
          Text(this.error).fontSize(14).fontColor($r('app.color.ui_secondary'))
        } else {
          List({ space: 8 }) {
            ForEach(this.entries, (item: FreeEntry) => {
              ListItem() {
                Row() {
                  Text(item.title.zh || item.title.en).layoutWeight(1).fontSize(16).fontColor($r('app.color.ui_text'))
                  SymbolGlyph($r('sys.symbol.plus_circle')).fontSize('21vp').fontColor([$r('app.color.ui_accent')])
                }
                .width('100%').padding(16).borderRadius(14).backgroundColor($r('app.color.ui_surface'))
                .onClick((): void => this.review(item))
              }
            }, (item: FreeEntry, index: number): string => index.toString() + '-' + item.title.en)
          }
          .width('100%').layoutWeight(1).scrollBar(BarState.Off)
        }
      }
    }
    .width('100%').height('100%')
  }
}
