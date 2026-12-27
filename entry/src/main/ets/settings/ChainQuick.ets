import { uiMaterial } from '@kit.ArkUI';
import { VpnProfile } from '../profiles/ProfileStore';
import { AppSettings, chainProvider, copySettings, validateChainSelection } from './SettingsStore';
import { tapFeedback } from '../components/TapFeedback';
import { nodeMaterial } from '../components/Material';

interface ProfileHop {
  id: string;
  node: string;
  group: boolean;
}

// A single chain can be active. Only an already configured profile can
// switch without a form. A provider always goes through the consent UI.
@Component
export struct HdyChainQuick {
  @Prop config: AppSettings;
  @Prop profiles: VpnProfile[];
  @Prop chainSide: string;
  @State private pressed: boolean = false;
  onOpen: () => void = (): void => {};
  onMethod?: (method: string) => void;
  onCommit: (next: AppSettings) => void = (_next: AppSettings): void => {};
  private previous?: ProfileHop;
  private readonly glass: uiMaterial.Material | undefined = nodeMaterial();

  private active(): boolean {
    return this.chainSide === this.config.chainStatus;
  }

  private title(): string {
    return this.chainSide === 'unblocker' ? '前置代理' : '落地代理';
  }

  private methodLabel(): string {
    if (!this.active()) {
      return '方式';
    }
    const provider = chainProvider(this.config.chainMode ?? '');
    return provider === 'warp' ? 'WARP' : (provider === 'psiphon' ? 'Psiphon' : '配置文件');
  }

  private selectedProfile(): ProfileHop | undefined {
    if (this.config.chainStatus === 'off' || this.config.chainMode !== 'profile' ||
      !this.config.chainProfileId || !this.config.chainNode) {
      return undefined;
    }
    return { id: this.config.chainProfileId, node: this.config.chainNode, group: !!this.config.chainGroup };
  }

  private tapToggle(): void {
    tapFeedback(this.getUIContext(), (active: boolean): void => { this.pressed = active; });
    this.toggle();
  }

  private toggle(): void {
    const next = copySettings(this.config);
    if (this.active()) {
      this.previous = this.selectedProfile();
      next.chainStatus = 'off';
      next.chainGroup = undefined;
      next.chainProfileId = '';
      next.chainNode = '';
      next.chainMode = 'profile';
      next.chainConsent = '';
      next.psiphonRegion = '';
      this.onCommit(next);
      return;
    }
    const source = this.config.chainStatus === 'off' ? this.previous : this.selectedProfile();
    if (!source || this.profiles.length === 0) {
      this.onOpen();
      return;
    }
    next.chainStatus = this.chainSide;
    next.chainMode = 'profile';
    next.chainConsent = '';
    next.psiphonRegion = '';
    next.chainProfileId = source.id;
    next.chainNode = source.node;
    next.chainGroup = source.group ? true : undefined;
    const profile = this.profiles.find((p: VpnProfile) => p.id === source.id);
    if (validateChainSelection(next, this.profiles[0].id, this.profiles[0].selected, profile?.nodes ?? [])) {
      this.onOpen();
      return;
    }
    this.onCommit(next);
  }

  private choose(method: string): void {
    if (this.onMethod) {
      this.onMethod(method);
    } else {
      this.onOpen();
    }
  }

  build() {
    Row({ space: 8 }) {
      Row({ space: 14 }) {
        SymbolGlyph(this.chainSide === 'unblocker' ?
          $r('sys.symbol.network_acceleration') : $r('sys.symbol.lock_shield'))
          .fontSize('22vp').fontColor([this.active() ?
            (this.chainSide === 'unblocker' ? '#D88427' : '#249968') : $r('app.color.ui_secondary')])
          .scale({ x: this.active() ? 1.1 : 1, y: this.active() ? 1.1 : 1 })
          .animation({ duration: 280, curve: Curve.EaseOut })
          .accessibilityLevel('no')
        Text(this.title()).fontSize(16).fontColor($r('app.color.ui_text')).layoutWeight(1)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1).constraintSize({ minHeight: 52 })
      .accessibilityText(this.title() + (this.active() ? '，已开启' : '，已关闭'))
      .id('hdy-quick-chain-' + this.chainSide).onClick((): void => this.tapToggle())
      Button({ type: ButtonType.Capsule }) {
        Row({ space: 4 }) {
          Text(this.methodLabel()).fontSize(14).maxFontScale(1.25)
            .fontColor(this.active() ? $r('app.color.ui_accent') : $r('app.color.ui_secondary'))
          SymbolGlyph($r('sys.symbol.chevron_down')).fontSize('12vp').fontColor([$r('app.color.ui_secondary')])
        }
      }
      .height(44).padding({ left: 12, right: 10 })
      .backgroundColor(this.active() ? $r('app.color.ui_container') : Color.Transparent)
      .systemMaterial(this.active() ? this.glass : undefined)
      .animation({ duration: 280, curve: Curve.EaseOut })
      .accessibilityText(this.title() + '方式').id('hdy-quick-method-' + this.chainSide)
      .bindMenu([
        { value: '关闭', enabled: this.active(), action: (): void => { if (this.active()) { this.toggle(); } } },
        { value: 'Psiphon', action: (): void => this.choose('psiphon') },
        { value: 'WARP', action: (): void => this.choose('warp') },
        { value: '配置文件', action: (): void => this.choose('profile') }
      ])
      Row() {
        Toggle({ type: ToggleType.Switch, isOn: this.active() }).selectedColor($r('app.color.ui_accent'))
          .hitTestBehavior(HitTestMode.None).focusable(false).accessibilityLevel('no')
      }
      .height(48).accessibilityText(this.title() + (this.active() ? '，已开启' : '，已关闭'))
      .id('hdy-quick-switch-' + this.chainSide).onClick((): void => this.tapToggle())
    }
    .width('100%').padding({ left: 4, right: 4, top: 3, bottom: 3 })
    .borderRadius(16).backgroundColor(this.pressed ? $r('app.color.ui_surface') : Color.Transparent)
  }
}
