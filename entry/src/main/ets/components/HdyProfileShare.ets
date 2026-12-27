import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { compactQrText, copyProfileText, exportProfileFile, profileFilename, profileQr, profileShareLink, shareProfileText,
  shareTextFile } from '../profiles/ProfileOutput';
import { HdyChoice } from '../settings/SettingsWidgets';
import { actionLabel } from './HdyActions';
import { HdyTvTransfer } from './HdyTvTransfer';
import { HdyShareOptions } from './HdyShareOptions';

@Component
export struct HdyProfileShare {
  @Prop name: string;
  @Prop source: string;
  @Prop content: string;
  @Prop nodeOnly: boolean = false;
  @Prop sealedOnly: boolean = false;
  @State private secure: boolean = false;
  @State private encoded: string = '';
  @State private compressedQr: boolean = false;
  @State private link: boolean = true;
  @State private television: boolean = false;
  @State private bitmap: image.PixelMap | undefined = undefined;
  @State private qrError: string = '';
  @State private action: string = '';
  private generation: number = 0;

  aboutToAppear(): void {
    this.link = !!this.source;
    this.renderQr();
  }

  aboutToDisappear(): void {
    ++this.generation;
    this.releaseQr();
  }

  private releaseQr(): void {
    const old = this.bitmap;
    this.bitmap = undefined;
    old?.release().catch((): void => {});
  }

  private sourceText(): string {
    return this.sealedOnly ? this.source : profileShareLink(this.source, this.name);
  }

  private text(): string {
    if (this.secure) {
      return this.encoded;
    }
    return this.link ? this.sourceText() : this.content;
  }

  private async renderQr(shorter: string = ''): Promise<void> {
    const ticket = ++this.generation;
    this.releaseQr();
    this.qrError = '';
    this.compressedQr = false;
    if (!this.text()) {
      return;
    }
    try {
      const shown = this.secure || this.sealedOnly ? this.text() : compactQrText(this.text());
      let result: image.PixelMap;
      try {
        result = await profileQr(shown);
      } catch (reason) {
        if (!shorter || ticket !== this.generation) {
          throw reason as Error;
        }
        result = await profileQr(shorter);
        if (ticket === this.generation) {
          this.compressedQr = true;
        }
      }
      if (ticket !== this.generation) {
        result.release().catch((): void => {});
        return;
      }
      this.bitmap = result;
    } catch (reason) {
      if (ticket === this.generation) {
        const message = (reason as Error).message;
        this.qrError = message === '内容过长，请改用复制或文件分享' ||
          message === '此设备不支持生成二维码' ? message : '无法生成二维码，请改用复制或文件分享';
      }
    }
  }

  private async output(action: string): Promise<void> {
    if (this.action || !this.text()) {
      return;
    }
    const ticket = this.generation;
    this.action = action;
    let message = '';
    try {
      const host = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (action === 'copy') {
        await copyProfileText(this.text());
        message = this.secure || this.sealedOnly ? '已复制分享内容' : this.link ? '已复制订阅链接' : '已复制配置内容';
      } else if (action === 'file') {
        if (await exportProfileFile(host, this.text())) {
          message = '已保存配置文件';
        }
      } else if (action === 'send-file') {
        await shareTextFile(host, this.text(), profileFilename(this.text()));
      } else {
        await shareProfileText(host, this.text(), this.link && !this.secure);
      }
    } catch {
      message = action === 'copy' ? '复制失败，请尝试保存文件' :
        (action === 'file' ? '文件未保存，请检查存储空间' : '无法打开分享面板，请尝试保存文件');
    } finally {
      if (ticket === this.generation) {
        this.action = '';
        if (message) {
          try {
            this.getUIContext().getPromptAction().showToast({ message: message });
          } catch {
            // A system picker may return as our window is being closed.
          }
        }
      }
    }
  }

  @Builder
  actionButton(key: string, label: string, primary: boolean) {
    Button(label)
      .id('hdy-share-' + key)
      .height(48)
      .padding({ left: 10, right: 10 })
      .labelStyle({ maxLines: 1, minFontSize: 12, maxFontSize: 16 })
      .fontSize(16)
      .fontWeight(FontWeight.Medium)
      .fontColor(primary ? $r('app.color.ui_control') : $r('app.color.ui_accent'))
      .backgroundColor(primary ? $r('app.color.ui_accent') : $r('app.color.ui_container'))
      .layoutWeight(1)
      .enabled(!this.action)
      .onClick((): void => { this.output(key); })
  }

  @Builder
  tvSheet() {
    HdyTvTransfer({ source: this.sourceText(), onBack: (): void => { this.television = false; } })
  }

  @Builder
  preview() {
        if (this.qrError) {
          Text(this.qrError)
            .id('hdy-share-qr-limit')
            .fontSize(15)
            .fontColor($r('app.color.ui_secondary'))
            .margin({ top: 18, bottom: 18 })
        } else {
          Stack() {
            if (this.bitmap) {
              Image(this.bitmap)
                .id('hdy-share-qr')
                .objectFit(ImageFit.Contain)
                .interpolation(ImageInterpolation.None)
                .width('100%')
                .height('100%')
                .privacySensitive(true)
                .accessibilityText(this.link ? '订阅二维码' : '配置二维码')
            } else {
              LoadingProgress().height(28).width(28).color($r('app.color.ui_accent'))
            }
          }
          .width('75%')
          .constraintSize({ maxWidth: 268 })
          .aspectRatio(1)
          .padding(10)
          .borderRadius(22)
          .backgroundColor(Color.White)
        }
    if (this.compressedQr) {
      Text('二维码使用压缩编码').fontSize(14).fontColor($r('app.color.ui_secondary'))
    }
    Text(this.sealedOnly ? '只分享原始密文，接收方仍需匹配原公钥。' :
          this.secure ? '请单独告知接收方所需的密码。' :
          this.nodeOnly ? '分享内容包含节点及其依赖，可能含密码和密钥。请只发给信任的人。' :
          this.link ? '链接可能包含订阅凭据，请只分享给信任的人。' :
          '配置可能包含节点密码和密钥，请妥善保管。')
          .fontSize(14)
          .fontColor($r('app.color.ui_secondary'))
          .textAlign(TextAlign.Center)
        if (this.text().length <= 256 * 1024) {
          Row({ space: 12 }) {
            this.actionButton('copy', this.secure || this.sealedOnly ? '复制' : this.link ? '复制链接' : '复制配置', false)
            this.actionButton('system', '分享', true)
          }
          .width('100%')
        }
        if (!this.secure && this.link && /^https?:\/\//i.test(this.source)) {
          Button({ type: ButtonType.Capsule }) {
            actionLabel($r('sys.symbol.tv_and_rectangle_portrait'), '发送到电视', $r('app.color.ui_accent'), false)
          }
          .id('hdy-share-tv')
          .width('100%')
          .height(48)
          .accessibilityText('发送到电视')
          .backgroundColor($r('app.color.ui_container'))
          .enabled(!this.action)
          .onClick((): void => { this.television = true; })
          .bindSheet($$this.television, this.tvSheet, {
            height: 416,
            preferType: SheetType.BOTTOM,
            showClose: false,
            maskColor: $r('app.color.ui_modal_mask'),
            dragBar: true,
            backgroundColor: $r('app.color.ui_background')
          })
        }
    Row({ space: 12 }) {
      this.actionButton('file', '保存到文件', false)
      this.actionButton('send-file', '分享文件', this.text().length > 256 * 1024)
    }
    .width('100%')
        if (this.action) {
          LoadingProgress().width(24).height(24).color($r('app.color.ui_accent'))
        }
  }

  build() {
    Scroll() {
      Column({ space: 18 }) {
        Text(this.name)
          .fontSize(23)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.ui_text'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .alignSelf(ItemAlign.Start)
        if (this.source) {
          HdyChoice({
            options: ['link', 'content'], labels: ['订阅链接', '配置内容'], choice: this.link ? 'link' : 'content',
            onPick: (key: string): void => {
              if (!this.action && this.link !== (key === 'link')) {
                this.encoded = '';
                this.link = key === 'link';
                this.renderQr();
              }
            }
          }).enabled(!this.action)
        }
        HdyChoice({
          options: ['regular', 'encodify'], labels: [this.sealedOnly ? '原始密文' : '直接分享', '加密与编码'],
          choice: this.secure ? 'encodify' : 'regular',
          onPick: (key: string): void => {
            if (this.action || this.secure === (key === 'encodify')) {
              return;
            }
            this.encoded = '';
            this.secure = key === 'encodify';
            this.renderQr();
          }
        }).enabled(!this.action)
        if (this.secure) {
          HdyShareOptions({ content: this.link ? this.sourceText() : this.content, sealedOnly: this.sealedOnly,
            onResult: (value: string, shorter?: string): void => {
              if (this.secure && this.encoded !== value) {
                this.encoded = value;
                this.renderQr(shorter);
              }
            } }).enabled(!this.action)
        }
        if (this.text()) {
          this.preview()
        }
      }
      .width('100%')
      .padding({ top: 16, bottom: 20 })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
  }
}
