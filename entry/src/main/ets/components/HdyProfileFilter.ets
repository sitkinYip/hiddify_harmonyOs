import { common } from '@kit.AbilityKit';
import { emptyFilter, FilterOptions, hasFilter, ProfileFilter } from '../profiles/ProfileFilter';
import { ProfileStore } from '../profiles/ProfileStore';
import { HdyChoice, HdySetting } from '../settings/SettingsWidgets';
import { HdyNodeIcon } from './HdyNodeIcon';

function patterns(text: string): string[] {
  // A comma can be part of a regular expression. Keep empty lines in the
  // editor, but omit them from the saved list.
  return text.split('\n').map((line: string): string => line.trim()).filter((s: string): boolean => !!s);
}

function flag(code: string): string {
  const offset = 0xdde6 - 65;
  return String.fromCharCode(0xd83c, offset + code.charCodeAt(0), 0xd83c, offset + code.charCodeAt(1));
}

function protocolName(key: string): string {
  switch (key) {
    case 'vless':
    case 'tuic':
    case 'ssh':
    case 'socks':
    case 'http':
    case 'warp':
    case 'masque':
    case 'dnstt': return key.toUpperCase();
    case 'vmess': return 'VMess';
    case 'shadowsocksr': return 'ShadowsocksR';
    case 'wireguard': return 'WireGuard';
    case 'anytls': return 'AnyTLS';
    case 'shadowtls': return 'ShadowTLS';
    case 'shadowquic': return 'ShadowQUIC';
    case 'gooserelay': return 'GooseRelay';
    case 'ikev2-client': return 'IKEv2';
    case 'sstp-client': return 'SSTP';
    case 'xray': return 'xray';
    default: return key.charAt(0).toUpperCase() + key.substring(1);
  }
}

@Component
export struct HdyProfileFilter {
  @Prop profileId: string;
  @Link draft: ProfileFilter;
  @State private included: string = '';
  @State private excluded: string = '';
  @State private onlyProtocols: boolean = false;
  @State private onlyCountries: boolean = false;
  @State private choices: FilterOptions = { protocols: [], countries: [] };
  @State private loading: boolean = true;
  @State private failed: boolean = false;
  private active: boolean = false;

  aboutToAppear(): void {
    this.active = true;
    this.included = this.draft.keepNames.join('\n');
    this.excluded = this.draft.dropNames.join('\n');
    this.onlyProtocols = this.draft.keepProtocols.length > 0;
    this.onlyCountries = this.draft.keepCountries.length > 0;
    this.load();
  }

  aboutToDisappear(): void {
    this.active = false;
  }

  private async load(): Promise<void> {
    this.loading = true;
    this.failed = false;
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const choices = await new ProfileStore(ctx).filterOptions(this.profileId);
      if (this.active) {
        this.choices = choices;
      }
    } catch {
      if (this.active) {
        this.failed = true;
      }
    } finally {
      if (this.active) {
        this.loading = false;
      }
    }
  }

  private reset(): void {
    this.getUIContext().getFocusController().clearFocus();
    this.included = '';
    this.excluded = '';
    this.onlyProtocols = false;
    this.onlyCountries = false;
    this.draft = emptyFilter();
  }

  private only(country: boolean): boolean {
    return country ? this.onlyCountries : this.onlyProtocols;
  }

  private selected(country: boolean): string[] {
    if (country) {
      return this.onlyCountries ? this.draft.keepCountries : this.draft.dropCountries;
    }
    return this.onlyProtocols ? this.draft.keepProtocols : this.draft.dropProtocols;
  }

  private options(country: boolean): string[] {
    // Keep saved values removable even when the new subscription has no
    // matching nodes or the full list could not be loaded.
    const values = country ? this.choices.countries : this.choices.protocols;
    return Array.from(new Set<string>(values.concat(this.selected(country))));
  }

  private select(country: boolean, only: boolean, values: string[]): void {
    if (country) {
      this.onlyCountries = only;
      this.draft.keepCountries = only ? values : [];
      this.draft.dropCountries = only ? [] : values;
    } else {
      this.onlyProtocols = only;
      this.draft.keepProtocols = only ? values : [];
      this.draft.dropProtocols = only ? [] : values;
    }
  }

  private toggle(country: boolean, key: string): void {
    const selected = this.selected(country);
    this.select(country, this.only(country), selected.includes(key) ?
      selected.filter((item: string): boolean => item !== key) : selected.concat(key));
  }

  @Builder
  names(keep: boolean) {
    Column({ space: 6 }) {
      Text(keep ? '名称包含' : '名称排除').fontSize(15).fontColor($r('app.color.ui_text'))
      TextArea({ text: keep ? this.included : this.excluded, placeholder: '每行一个正则表达式' })
        .id(keep ? 'hdy-filter-keep-names' : 'hdy-filter-drop-names')
        .barState(BarState.Off)
        .enableAutoFill(false)
        .fontSize(15)
        .maxLines(4)
        .constraintSize({ minHeight: 52, maxHeight: 160 })
        .padding(14)
        .borderRadius(14)
        .backgroundColor($r('app.color.ui_surface'))
        .onChange((text: string): void => {
          if (keep) {
            this.included = text;
            this.draft.keepNames = patterns(text);
          } else {
            this.excluded = text;
            this.draft.dropNames = patterns(text);
          }
        })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  @Builder
  chip(country: boolean, key: string) {
    Button({ type: ButtonType.Capsule }) {
      Row({ space: 6 }) {
        if (country) {
          HdyNodeIcon({ label: flag(key), diameter: 20, selected: this.selected(country).includes(key) })
        } else if (this.selected(country).includes(key)) {
          SymbolGlyph($r('sys.symbol.checkmark')).fontSize('15vp').fontColor([$r('app.color.ui_accent')])
        }
        Text(country ? key : protocolName(key))
          .fontSize(14).maxLines(1).maxFontScale(1.35)
          .fontColor(this.selected(country).includes(key) ? $r('app.color.ui_accent') : $r('app.color.ui_text'))
      }
    }
    .id((country ? 'hdy-filter-country-' : 'hdy-filter-protocol-') + key)
    .constraintSize({ minHeight: 44, maxWidth: '100%' })
    .padding({ left: 13, right: 13 })
    .margin({ right: 6, bottom: 6 })
    .backgroundColor(this.selected(country).includes(key) ? $r('app.color.ui_container') : $r('app.color.ui_surface'))
    .animation({ duration: 160, curve: Curve.EaseOut })
    .accessibilityText((this.selected(country).includes(key) ? '已选，' : '') + (country ? key : protocolName(key)))
    .onClick((): void => this.toggle(country, key))
  }

  @Builder
  group(country: boolean, prefix: string) {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text(country ? '地区' : '协议')
          .fontSize(15)
          .fontColor($r('app.color.ui_text'))
          .layoutWeight(1)
        Column() {
          HdyChoice({
            options: [prefix + 'keep', prefix + 'drop'],
            labels: ['仅保留', '排除'],
            choice: prefix + (this.only(country) ? 'keep' : 'drop'),
            onPick: (mode: string): void => this.select(country, mode === prefix + 'keep', this.selected(country))
          })
        }.width('60%')
      }
      .width('100%')
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.options(country), (key: string) => {
          this.chip(country, key)
        }, (key: string): string => prefix + key)
      }.width('100%')
    }
    .width('100%')
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        this.names(true)
        this.names(false)
        if (this.loading) {
          LoadingProgress().width(28).height(28).color($r('app.color.ui_accent')).alignSelf(ItemAlign.Center)
        } else if (this.failed) {
          Row({ space: 8 }) {
            Text('无法读取节点').layoutWeight(1).fontSize(15).fontColor($r('app.color.ui_error'))
            Button('重试')
              .id('hdy-filter-retry')
              .height(44)
            .padding({ left: 16, right: 16 })
            .backgroundColor($r('app.color.ui_container'))
              .fontColor($r('app.color.ui_accent'))
              .onClick((): void => { this.load(); })
          }.width('100%')
        }
        if (this.options(false).length) {
          this.group(false, 'filter-protocol-')
        }
        if (this.options(true).length) {
          this.group(true, 'filter-country-')
        }
        Column() {
          HdySetting({
            icon: $r('sys.symbol.lock_shield'), label: '排除不安全的节点',
            switchRow: true, checked: this.draft.dropInsecure,
            onSwitch: (value: boolean): void => { this.draft.dropInsecure = value; }
          }).id('hdy-filter-insecure')
          HdySetting({
            icon: $r('sys.symbol.rectangle_on_rectangle'), label: '按节点内容去重',
            switchRow: true, checked: this.draft.dropDuplicates,
            onSwitch: (value: boolean): void => { this.draft.dropDuplicates = value; }
          }).id('hdy-filter-duplicates')
        }.width('100%')
        if (hasFilter(this.draft)) {
          Text('没有匹配节点时，保留上次可用的节点。')
            .fontSize(14)
            .fontColor($r('app.color.ui_secondary'))
          Button('重置筛选')
            .id('hdy-filter-reset')
            .width('100%')
            .height(46)
            .fontSize(16)
            .backgroundColor(Color.Transparent)
            .fontColor($r('app.color.ui_accent'))
            .onClick((): void => this.reset())
        }
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
      .padding({ top: 10, bottom: 18 })
    }
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
    .width('100%')
    .height('100%')
  }
}
