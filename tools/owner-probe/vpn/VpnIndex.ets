import { vpnExtension } from '@kit.NetworkKit';
import { isolated, probeWant } from '../OwnerFixture';
import { sendSamples } from '../ProbeClient';

@Entry
@Component
struct Index {
  @State private message: string = '';
  @State private busy: boolean = false;
  @State private requested: boolean = false;
  private generation: number = 0;
  private visible: boolean = true;

  onPageShow(): void {
    this.visible = true;
  }

  onPageHide(): void {
    this.visible = false;
  }

  aboutToDisappear(): void {
    if (this.requested) {
      this.stop();
    }
  }

  private async start(): Promise<void> {
    if (this.busy || !this.visible || this.requested) {
      return;
    }
    if (!isolated()) {
      this.message = '尚未确认模拟器离线，已阻止启动。';
      return;
    }
    this.busy = true;
    this.requested = true;
    const id = ++this.generation;
    try {
      const want = probeWant();
      want.parameters = { clicked: Date.now() };
      await vpnExtension.startVpnExtensionAbility(want);
      if (id === this.generation) {
        this.message = '请本人确认系统请求。看到 ready 后可发送测试样本。若授权后系统丢失启动参数，请先停止再启动。';
      }
    } catch {
      if (id === this.generation) {
        this.message = '授权取消或启动失败。';
        this.requested = false;
      }
    } finally {
      if (id === this.generation) {
        this.busy = false;
      }
    }
  }

  private async send(): Promise<void> {
    if (this.busy || !this.visible || !this.requested) {
      return;
    }
    const id = this.generation;
    this.busy = true;
    try {
      const status = await sendSamples((): boolean => this.visible && this.requested && id === this.generation);
      if (id === this.generation) {
        this.message = status;
      }
    } finally {
      if (id === this.generation) {
        this.busy = false;
      }
    }
  }

  private async stop(): Promise<void> {
    this.generation++;
    this.requested = false;
    this.busy = true;
    try {
      await vpnExtension.stopVpnExtensionAbility(probeWant());
      this.message = '已请求停止。请核对测试网卡已移除。';
    } catch {
      this.message = '请核对测试 VPN 已停止。';
    } finally {
      this.busy = false;
    }
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        Text('VPN 首包归属').fontSize(23).fontWeight(FontWeight.Medium)
        Text('仅限离线模拟器。只接收本测试应用的两个保留地址，不转发。最多运行 45 秒。')
          .fontSize(16).lineHeight(24)
        Button('请求测试 VPN 授权').id('probe-start').width('100%').height(48)
          .enabled(!this.busy && !this.requested).onClick((): void => { this.start(); })
        Button('发送 4 组本地样本').id('probe-send').width('100%').height(48)
          .enabled(!this.busy && this.requested).onClick((): void => { this.send(); })
        Button('停止测试 VPN').id('probe-stop').width('100%').height(48)
          .enabled(this.requested).onClick((): void => { this.stop(); })
        Text(this.message).fontSize(15).lineHeight(22).width('100%')
      }.padding(24).width('100%')
    }.height('100%').width('100%')
  }
}
