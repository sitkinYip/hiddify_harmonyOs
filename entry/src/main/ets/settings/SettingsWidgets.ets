import { uiMaterial } from '@kit.ArkUI';
import { nodeMaterial } from '../components/Material';

export const EGRESS: string[] = ['proxy', 'direct', 'block'];
export const EGRESS_NAMES: string[] = ['代理', '直连', '拦截'];
export const APP_MODES: string[] = ['all', 'include', 'exclude'];
export const APP_NAMES: string[] = ['全部', '仅代理', '绕过'];
export const RESOLVERS: string[] = ['cloudflare', 'google', 'quad9'];
export const RESOLVER_NAMES: string[] = ['Cloudflare', 'Google', 'Quad9'];

@Component
export struct HdyChoice {
  private readonly surface: uiMaterial.Material | undefined = nodeMaterial();
  @Prop options: string[];
  @Prop labels: string[];
  @Prop choice: string;
  @State private focusedKey: string = '';
  onPick: (key: string) => void = (_key: string): void => {};

  build() {
    Row({ space: 3 }) {
      ForEach(this.options, (key: string, i: number) => {
        Button({ type: ButtonType.Capsule }) {
          Text(this.labels[i])
            .textAlign(TextAlign.Center)
            .maxLines(1)
            .minFontSize(12).maxFontSize(14)
            .maxFontScale(1.35)
            .fontWeight(key === this.choice ? FontWeight.Medium : FontWeight.Regular)
            .fontColor(key === this.choice ? $r('app.color.ui_accent') : $r('app.color.ui_secondary'))
        }
        .layoutWeight(1)
        .padding({ left: 4, right: 4 })
        .constraintSize({ minHeight: 44 })
        // The glass effect can be virtually clear on a flat sheet. Keep a
        // persistent tint so the selected segment is visible at rest.
        .backgroundColor(key === this.choice ? $r('app.color.ui_container') : Color.Transparent)
        .systemMaterial(key === this.choice ? this.surface : undefined)
        .outline({ width: this.focusedKey === key ? 2 : 0, color: $r('app.color.ui_accent'), radius: 24 })
        .onFocus((): void => { this.focusedKey = key; })
        .onBlur((): void => {
          if (this.focusedKey === key) {
            this.focusedKey = '';
          }
        })
        .animation({ duration: 180, curve: Curve.EaseInOut })
        .accessibilityText((key === this.choice ? '已选，' : '') + this.labels[i])
        .id('hdy-choice-' + key)
        .onClick((): void => this.onPick(key))
      }, (key: string): string => key)
    }
    .width('100%')
    .padding(3)
    .borderRadius(25)
    .backgroundColor($r('app.color.ui_surface'))
  }
}

@Component
export struct HdySetting {
  @Prop icon: Resource;
  @Prop label: string;
  @Prop summary: string = '';
  @Prop iconTint: string = '';
  @Prop switchTint: string = '';
  @Prop switchRow: boolean = false;
  @Prop checked: boolean = false;
  @State private pressed: boolean = false;
  onOpen: () => void = (): void => {};
  onSwitch: (next: boolean) => void = (_next: boolean): void => {};

  build() {
    Row({ space: 14 }) {
      SymbolGlyph(this.icon)
        .fontSize('22vp')
        .fontColor([this.iconTint || $r('app.color.ui_secondary')])
        .accessibilityLevel('no')
      Column({ space: 4 }) {
        Text(this.label)
          .fontSize(16)
          .fontColor($r('app.color.ui_text'))
        if (this.summary) {
          Text(this.summary)
            .fontSize(14)
            .fontColor($r('app.color.ui_secondary'))
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (this.switchRow) {
        Toggle({ type: ToggleType.Switch, isOn: this.checked })
          .selectedColor(this.switchTint || $r('app.color.ui_accent'))
          .accessibilityLevel('no')
          .focusable(false)
          .hitTestBehavior(HitTestMode.None)
      } else {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize('15vp')
          .fontColor([$r('app.color.ui_secondary')])
          .accessibilityLevel('no')
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 58 })
    .padding({ left: 4, right: 4, top: 10, bottom: 10 })
    .borderRadius(16)
    .backgroundColor(this.pressed ? $r('app.color.ui_surface') : Color.Transparent)
    .animation({ duration: this.pressed ? 70 : 170, curve: Curve.EaseOut })
    .onTouch((event: TouchEvent): void => {
      if (event.type !== TouchType.Move) {
        this.pressed = event.type === TouchType.Down;
      }
    })
    .accessibilityText(this.label + (this.switchRow ? (this.checked ? '，已开启' : '，已关闭') : '') +
      (this.summary ? '，' + this.summary : ''))
    .onClick((): void => {
      if (this.switchRow) {
        this.onSwitch(!this.checked);
      } else {
        this.onOpen();
      }
    })
  }
}

@Component
export struct HdyField {
  @Prop label: string;
  @Prop textValue: string;
  @Prop hint: string = '';
  @Prop numeric: boolean = false;
  @Prop multiple: boolean = false;
  @State private focused: boolean = false;
  onEdit: (next: string) => void = (_next: string): void => {};

  build() {
    Column({ space: 6 }) {
      Text(this.label)
        .fontSize(14)
        .fontColor(this.focused ? $r('app.color.ui_accent') : $r('app.color.ui_secondary'))
        .animation({ duration: 150, curve: Curve.EaseOut })
        .margin({ left: 4 })
      if (this.multiple) {
        TextArea({ text: this.textValue, placeholder: this.hint })
          .barState(BarState.Off)
          .enableAutoFill(false)
          .fontSize(15)
          .maxLines(5)
          .constraintSize({ minHeight: 52, maxHeight: 160 })
          .padding(14)
          .borderRadius(14)
          .backgroundColor($r('app.color.ui_surface'))
          .onFocus((): void => { this.focused = true; })
          .onBlur((): void => { this.focused = false; })
          .onChange(this.onEdit)
      } else {
        TextInput({ text: this.textValue, placeholder: this.hint })
          .type(this.numeric ? InputType.Number : InputType.Normal)
          .enableAutoFill(false)
          .fontSize(15)
          .height(50)
          .borderRadius(14)
          .backgroundColor($r('app.color.ui_surface'))
          .onFocus((): void => { this.focused = true; })
          .onBlur((): void => { this.focused = false; })
          .onChange(this.onEdit)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
