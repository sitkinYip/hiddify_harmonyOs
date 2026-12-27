import { uiMaterial } from '@kit.ArkUI';
import { nodeMaterial } from '../components/Material';
import { HdyField, HdySetting } from './SettingsWidgets';
import { ProviderField, PSIPHON_FIELDS, WARP_FIELDS, WARP_SCAN, WARP_MASQUE, WARP_NOISE, WARP_AWG,
  showProviderField } from './ProviderOptions';

@Component
export struct HdyProviderFields {
  @Prop entryHop: boolean;
  @Prop method: string;
  @Prop values: Record<string, string>;
  @State private opened: string[] = [];
  private readonly glass: uiMaterial.Material | undefined = nodeMaterial();
  onChange: (data: Record<string, string>) => void = (_data: Record<string, string>): void => {};

  private change(key: string, value: string): void {
    const next: Record<string, string> = {};
    for (const name of Object.keys(this.values)) {
      next[name] = this.values[name];
    }
    next[key] = value;
    this.onChange(next);
  }

  private reset(fields: ProviderField[]): void {
    const next: Record<string, string> = {};
    for (const key of Object.keys(this.values)) {
      if (!fields.some((field: ProviderField) => field.key === key)) {
        next[key] = this.values[key];
      }
    }
    this.onChange(next);
  }

  private expand(id: string): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseOut }, (): void => {
      this.opened = this.opened.includes(id) ? this.opened.filter((key: string) => key !== id) :
        this.opened.concat([id]);
    });
  }

  private choices(field: ProviderField): string[] {
    if (field.key === 'protocol-mode' && !this.entryHop) {
      return (field.choices ?? []).slice(0, 3);
    }
    if (field.key === 'endpoint' && this.method === 'warp_masque') {
      return (field.choices ?? []).slice(0, 2);
    }
    return field.choices ?? [];
  }

  private selected(field: ProviderField): number {
    return Math.max(0, this.choices(field).indexOf(this.values[field.key] ?? ''));
  }

  private menu(field: ProviderField): SelectOption[] {
    return this.choices(field).map((choice: string, index: number): SelectOption => {
      const option: SelectOption = { value: field.labels?.[index] ?? choice };
      return option;
    });
  }

  private changed(fields: ProviderField[]): boolean {
    return fields.some((f: ProviderField) => {
      const value = this.values[f.key];
      return !!value && value !== (f.toggle !== undefined ? String(f.toggle) : f.choices?.[0]);
    });
  }

  @Builder
  field(item: ProviderField) {
    if (item.choices) {
      Row({ space: 8 }) {
        Text(item.name).layoutWeight(1).fontSize(16).fontColor($r('app.color.ui_text'))
        Select(this.menu(item))
          .selected(this.selected(item))
          .value(item.labels?.[this.selected(item)] ?? '')
          .fontColor($r('app.color.ui_accent'))
          .backgroundColor($r('app.color.ui_surface'))
          .constraintSize({ minHeight: 44, maxWidth: '64%' })
          .onSelect((i: number): void => {
            const choice = this.choices(item)[i];
            if (choice !== undefined) {
              this.change(item.key, choice);
            }
          })
          .id('hdy-provider-' + item.key)
      }.width('100%')
    } else if (item.toggle !== undefined) {
      HdySetting({
        icon: $r('sys.symbol.slider_horizontal_2'), label: item.name, switchRow: true,
        checked: this.values[item.key] ? this.values[item.key] === 'true' : item.toggle,
        summary: item.hint ?? '',
        onSwitch: (checked: boolean): void => this.change(item.key, String(checked))
      }).id('hdy-provider-' + item.key)
    } else if (item.secret) {
      Column({ space: 6 }) {
        Text(item.name).fontSize(14).fontColor($r('app.color.ui_secondary')).margin({ left: 4 })
        TextInput({ text: this.values[item.key] ?? '', placeholder: '未设置' })
          .type(InputType.Password).enableAutoFill(false).copyOption(CopyOptions.None)
          .fontSize(15).height(50).borderRadius(14).backgroundColor($r('app.color.ui_surface'))
          .onChange((value: string): void => this.change(item.key, value))
          .id('hdy-provider-' + item.key)
      }.width('100%').alignItems(HorizontalAlign.Start)
    } else {
      HdyField({
        label: item.name, hint: item.hint ?? (item.range ? '自动，如 2-4' : '自动'),
        textValue: this.values[item.key] ?? '', numeric: item.max !== undefined,
        onEdit: (value: string): void => this.change(item.key, value)
      }).id('hdy-provider-' + item.key)
    }
  }

  @Builder
  fields(group: ProviderField[]) {
    ForEach(group, (item: ProviderField) => {
      if (showProviderField(item.key, this.entryHop, this.method, this.values)) {
        this.field(item)
      }
    }, (item: ProviderField): string => item.key)
  }

  @Builder
  section(id: string, name: string, group: ProviderField[]) {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        Row({ space: 10 }) {
          Text(name).fontSize(16).fontColor($r('app.color.ui_text')).layoutWeight(1)
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize('15vp')
            .fontColor([$r('app.color.ui_secondary')])
            .rotate({ angle: this.opened.includes(id) ? 90 : 0 })
            .animation({ duration: 180, curve: Curve.EaseOut })
        }
        .layoutWeight(1).constraintSize({ minHeight: 48 })
        .accessibilityText((this.opened.includes(id) ? '收起' : '展开') + name)
        .id('hdy-provider-' + id)
        .onClick((): void => this.expand(id))
        if (this.changed(group)) {
          Button('重置').fontSize(14).height(44)
            .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_surface'))
            .systemMaterial(this.glass).id('hdy-provider-reset-' + id)
            .onClick((): void => this.reset(group))
        }
      }.width('100%')
      if (this.opened.includes(id)) {
        Column({ space: 12 }) {
          this.fields(group)
        }.width('100%').padding({ bottom: 10 })
        .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -4 })))
      }
    }.width('100%').padding({ left: 12, right: 12, top: 4, bottom: 4 })
    .borderRadius(18).backgroundColor($r('app.color.ui_container'))
  }

  build() {
    Column({ space: 12 }) {
      if (this.method === 'psiphon') {
        this.fields(PSIPHON_FIELDS)
      } else {
        this.fields(WARP_FIELDS)
        if (this.entryHop) {
          if (this.values['endpoint'] === 'scan') {
            this.section('scan', '查找端点', WARP_SCAN)
          }
          if (this.method !== 'warp_masque') {
            this.section('noise-group', '握手噪声', WARP_NOISE)
          }
          if (this.method === 'warp_auto' || this.method === 'warp_masque') {
            this.section('masque', 'MASQUE', WARP_MASQUE)
          }
          if (this.method === 'warp_auto' || this.method === 'warp_awg') {
            this.section('awg', 'AmneziaWG', WARP_AWG)
          }
        }
      }
    }.width('100%')
  }
}
