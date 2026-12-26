import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { televisionTarget, TransferResult, TvTransfer } from '../profiles/TvTransfer';
import { actionLabel } from './HdyActions';

function message(result: TransferResult): string {
  switch (result) {
    case TransferResult.Sent: return '链接已发送，请在电视上确认导入。';
    case TransferResult.InvalidAddress: return '请扫描电视上的配对码，或输入完整的局域网地址和六位配对码。';
    case TransferResult.InvalidLink: return '此订阅链接无效。';
    case TransferResult.TooLarge: return '订阅链接超过电视接收上限。';
    case TransferResult.Busy: return '电视待导入的链接已满，请先在电视上处理。';
    case TransferResult.Expired: return '配对码已失效，请在电视上重新打开添加页面后扫码。';
    case TransferResult.NoNetwork: return '请连接电视所在的无线或有线网络。';
    case TransferResult.Cancelled: return '已停止发送，请在电视上核对接收情况。';
    default: return '未收到确认，请检查两台设备是否在同一局域网。';
  }
}

@Component
export struct HdyTvTransfer {
  @Prop source: string;
  onBack: () => void = (): void => {};
  @State private address: string = '';
  @State private stage: string = '';
  @State private feedback: string = '';
  private active: boolean = false;
  private transfer?: TvTransfer;

  aboutToAppear(): void {
    this.active = true;
  }

  aboutToDisappear(): void {
    this.active = false;
    this.transfer?.cancel();
  }

  private async scan(): Promise<void> {
    if (this.stage || !this.active) {
      return;
    }
    this.feedback = '';
    if (!canIUse('SystemCapability.Multimedia.Scan.ScanBarcode')) {
      this.feedback = '此设备不支持扫码，请输入配对地址。';
      return;
    }
    this.stage = 'scan';
    try {
      const host = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const scan = await scanBarcode.startScanForResult(host, {
        scanTypes: [scanCore.ScanType.QR_CODE], enableAlbum: true
      });
      if (this.active) {
        const target = televisionTarget(scan.originalValue ?? '');
        this.address = target ? target.authority + '/' + target.code : '';
        this.feedback = target ? '' : message(TransferResult.InvalidAddress);
      }
    } catch (error) {
      if (this.active && (error as BusinessError).code !== 1000500002) {
        this.feedback = '无法扫码，请重试或输入配对地址。';
      }
    } finally {
      if (this.active) {
        this.stage = '';
      }
    }
  }

  private confirm(): void {
    if (this.stage || !this.active) {
      return;
    }
    const address = this.address;
    const target = televisionTarget(address);
    if (!target) {
      this.feedback = message(TransferResult.InvalidAddress);
      return;
    }
    const source = this.source;
    this.getUIContext().showAlertDialog({
      title: '发送到 ' + target.authority + '？',
      message: '局域网内将明文传输订阅链接，可能包含访问凭据。请核对电视地址，确认网络可信。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '发送', action: (): void => {
        if (this.active && !this.stage && address === this.address && source === this.source) {
          this.sendLink();
        }
      } }
    });
  }

  private async sendLink(): Promise<void> {
    this.stage = 'sending';
    this.feedback = '';
    this.transfer = new TvTransfer();
    let result = TransferResult.Unreachable;
    try {
      result = await this.transfer.send(this.address, this.source);
    } catch {
      this.transfer.cancel();
    } finally {
      this.transfer = undefined;
    }
    if (this.active) {
      if (result === TransferResult.Sent || result === TransferResult.Expired) {
        this.address = '';
      }
      this.feedback = message(result);
      this.stage = result === TransferResult.Sent ? 'sent' : '';
    }
  }

  @Builder
  pairing() {
    Text('在同一局域网内，打开电视端 Hiddify 的「添加配置文件」。')
      .fontSize(15)
      .fontColor($r('app.color.ui_secondary'))
      .alignSelf(ItemAlign.Start)
    Button({ type: ButtonType.Capsule }) {
      actionLabel($r('sys.symbol.qrcode'), '扫描电视二维码', $r('app.color.ui_accent'), false)
    }
    .id('hdy-tv-scan')
    .height(48)
    .width('100%')
    .enabled(!this.stage)
    .accessibilityText('扫描电视二维码')
    .backgroundColor($r('app.color.ui_container'))
    .onClick((): void => { this.scan(); })
    TextInput({ text: this.address, placeholder: '或输入地址，如 192.168.1.20:41234/123456' })
      .id('hdy-tv-address')
      .height(52)
      .width('100%')
      .fontSize(15)
      .enableAutoFill(false)
      .copyOption(CopyOptions.None)
      .maxLength(128)
      .enabled(!this.stage)
      .accessibilityText('电视配对地址')
      .fontColor($r('app.color.ui_text'))
      .backgroundColor($r('app.color.ui_surface'))
      .onChange((value: string): void => {
        this.address = value;
        this.feedback = '';
      })
      .onSubmit((): void => this.confirm())
  }

  @Builder
  controls() {
    Row({ space: 12 }) {
      Button(this.stage === 'sent' ? '完成' : '取消')
        .id('hdy-tv-close')
        .fontSize(16)
        .fontColor($r('app.color.ui_accent'))
        .backgroundColor($r('app.color.ui_container'))
        .layoutWeight(1)
        .height(48)
        .onClick((): void => {
          if (this.transfer) {
            this.transfer.cancel();
          } else {
            this.onBack();
          }
        })
      if (this.stage !== 'sent') {
        Button('发送')
          .id('hdy-tv-send')
          .fontSize(16)
          .fontColor($r('app.color.ui_control'))
          .backgroundColor($r('app.color.ui_accent'))
          .layoutWeight(1)
          .height(48)
          .enabled(!this.stage && !!this.address.trim())
          .onClick((): void => this.confirm())
      }
    }
    .width('100%')
  }

  build() {
    Scroll() {
      Column({ space: 16 }) {
        Text('发送到电视')
          .fontSize(23)
          .fontColor($r('app.color.ui_text'))
          .fontWeight(FontWeight.Medium)
          .alignSelf(ItemAlign.Start)
        if (this.stage !== 'sent') {
          this.pairing()
        }
        if (this.stage === 'sending') {
          LoadingProgress().color($r('app.color.ui_accent')).width(26).height(26).accessibilityText('正在发送')
        } else if (this.feedback) {
          Text(this.feedback)
            .id('hdy-tv-feedback')
            .fontSize(15)
            .fontColor(this.stage === 'sent' ? $r('app.color.ui_text') : $r('app.color.ui_error'))
            .alignSelf(ItemAlign.Start)
        }
        this.controls()
      }
      .width('100%')
      .padding({ top: 12, left: 22, right: 22, bottom: 26 })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
  }
}
