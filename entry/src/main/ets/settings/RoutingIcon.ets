import { AppEntry } from './AppCatalog';
import { appMark, AppMark } from './AppMarks';

const COLORS: string[] = ['#3855A2', '#1B7468', '#824C91', '#486078', '#995734', '#5756A5'];

function systemMark(label: string): Resource | undefined {
  switch (label) {
    case '设置': return $r('sys.symbol.gearshape_fill');
    case '图库': return $r('sys.symbol.picture_fill');
    case '浏览器': return $r('sys.symbol.compass');
    case '相机': return $r('sys.symbol.camera_fill');
    case '电话': return $r('sys.symbol.phone_fill');
    case '联系人': return $r('sys.symbol.person_fill');
    case '信息': return $r('sys.symbol.message_fill');
    case '文件管理': return $r('sys.symbol.folder_fill');
    case '日历': return $r('sys.symbol.calendar');
    case '音乐': return $r('sys.symbol.music_fill');
    case '计算器': return $r('sys.symbol.calculator_fill');
    case '地图': return $r('sys.symbol.map');
    case '时钟': return $r('sys.symbol.clock_fill');
    case '电子邮件': return $r('sys.symbol.envelope_fill');
    case '应用市场': return $r('sys.symbol.bag_fill');
    case '天气': return $r('sys.symbol.sun_max_fill');
    case '备忘录': return $r('sys.symbol.notepad_fill');
    default: return undefined;
  }
}

@Component
export struct RoutingIcon {
  @Prop app: AppEntry;
  @Prop ordinal: number;
  private icon: AppMark | undefined = undefined;
  private symbol: Resource | undefined = undefined;
  @State private failed: boolean = false;
  @State private loaded: boolean = false;

  aboutToAppear(): void {
    // LazyForEach keys include both bundle name and label. Resolve once per row.
    this.icon = appMark(this.app.label, this.app.bundleName);
    this.symbol = systemMark(this.app.label);
  }

  private initial(): string {
    return Array.from(this.app.label === this.app.bundleName ?
      this.app.bundleName.split('.').pop() || this.app.label : this.app.label)[0].toUpperCase();
  }

  build() {
    Stack() {
      if (this.app.iconData && !this.failed) {
        Image('data:image/png;base64,' + this.app.iconData)
          .width(40)
          .height(40)
          .objectFit(ImageFit.Contain)
          .id((this.loaded ? 'hdy-app-png-' : 'hdy-app-loading-') + this.ordinal)
          .onComplete((): void => { this.loaded = true; })
          .onError((): void => { this.failed = true; })
      } else if (this.icon) {
        Image(this.icon.icon)
          .id('hdy-app-icon-' + this.ordinal)
          .objectFit(ImageFit.Contain)
          .fillColor(Color.White)
          .width(25)
          .height(25)
      } else if (this.symbol) {
        SymbolGlyph(this.symbol)
          .id('hdy-app-symbol-' + this.ordinal)
          .fontSize('24vp')
          .fontColor([Color.White])
      } else {
        Text(this.initial())
          .fontColor(Color.White)
          .fontSize(18)
          .fontWeight(FontWeight.Medium)
          .maxLines(1)
      }
    }
    .width(40)
    .height(40)
    .borderRadius(12)
    .clip(true)
    .backgroundColor(this.app.iconData && !this.failed ? Color.Transparent :
      (this.icon ? this.icon.color : COLORS[this.app.label.charCodeAt(0) % COLORS.length]))
    .accessibilityLevel('no')
  }
}
