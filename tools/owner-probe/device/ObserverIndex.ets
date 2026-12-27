import { fileIo } from '@kit.CoreFileKit';
import { vpnExtension } from '@kit.NetworkKit';
import { DEADLINE, noVpn, observerWant } from '../DeviceFixture';

@Entry
@Component
struct Index {
  @State private message: string = '';
  @State private requested: boolean = false;
  private timer: number = -1;
  private click = this.getUIContext().getHostContext()?.cacheDir + '/observer-click';

  private reset(): void {
    clearTimeout(this.timer);
    this.requested = false;
    try {
      fileIo.unlinkSync(this.click);
    } catch {
      // The extension normally consumes this marker itself.
    }
  }

  private async start(): Promise<void> {
    if (this.requested) {
      return;
    }
    if (!noVpn()) {
      this.message = '请先确认其他 VPN 已断开。';
      return;
    }
    this.requested = true;
    try {
      const file = fileIo.openSync(this.click, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY |
        fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(file.fd, String(Date.now()));
      } finally {
        fileIo.closeSync(file);
      }
      this.timer = setTimeout((): void => { this.reset(); }, DEADLINE + 1000);
      this.message = '请确认系统授权。看到 ready 后依次使用客户端 A、B。';
      await vpnExtension.startVpnExtensionAbility(observerWant());
    } catch {
      this.reset();
      this.message = '未能启动，请检查授权。';
    }
  }

  private async stop(): Promise<void> {
    this.reset();
    try {
      await vpnExtension.stopVpnExtensionAbility(observerWant());
      this.message = '已请求停止，请核对测试网卡已移除。';
    } catch {
      this.message = '请核对测试 VPN 已停止。';
    }
  }

  aboutToDisappear(): void {
    if (this.requested) {
      this.stop();
    }
  }

  build() {
    Column({ space: 18 }) {
      Text('VPN 首包归属').fontSize(24).fontWeight(FontWeight.Medium)
      Text('仅接收两个测试应用发往保留地址的样本。不会转发，最多运行 60 秒。').fontSize(16).lineHeight(24)
      Button('请求测试 VPN 授权').id('pair-start').width('100%').height(48)
        .enabled(!this.requested).onClick((): void => { this.start(); })
      Button('停止测试 VPN').id('pair-stop').width('100%').height(48)
        .onClick((): void => { this.stop(); })
      Text(this.message).fontSize(16).lineHeight(24)
    }.padding(24).width('100%').height('100%').justifyContent(FlexAlign.Center)
  }
}
