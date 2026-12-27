import { send } from '../Client';
import { CLIENTS } from '../DeviceFixture';

@Entry
@Component
struct Index {
  @State private message: string = '';
  @State private busy: boolean = false;
  private generation: number = 0;
  private info = this.getUIContext().getHostContext()?.applicationInfo;

  onPageHide(): void {
    this.generation++;
  }

  private async run(): Promise<void> {
    if (this.busy || !this.info) {
      return;
    }
    this.busy = true;
    const id = ++this.generation;
    try {
      this.message = await send(this.info.name, this.info.uid, (): boolean => id === this.generation);
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column({ space: 18 }) {
      Text(this.info?.name === CLIENTS[0] ? '测试客户端 A' : '测试客户端 B')
        .fontSize(24).fontWeight(FontWeight.Medium)
      Button(this.busy ? '发送中…' : '发送 4 组本地样本').width('100%').height(48).id('pair-send')
        .enabled(!this.busy).onClick((): void => { this.run(); })
      Text(this.message).fontSize(16).lineHeight(24)
    }.padding(24).width('100%').height('100%').justifyContent(FlexAlign.Center)
  }
}
