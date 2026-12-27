import { common } from '@kit.AbilityKit';
import { AppSettings, copySettings, validateSettings, defaultIdentity, loadIdentity, SubscriptionIdentity,
  TUN_STACKS, validIdentity, validTunnelRange } from './SettingsStore';
import { HdyChoice, HdyField, HdySetting } from './SettingsWidgets';
import { useEnglish } from './Experience';
import { experimentalStack } from './TunnelOptions';
import { makeSubscriptionSeed } from '../profiles/ProfileIdentity';
import { copyProfileText } from '../profiles/ProfileOutput';

@Component
export struct HdyTuning {
  @Prop config: AppSettings;
  @Prop selfBundle: string;
  @Prop inbound: boolean;
  @Prop advanced: boolean = false;
  @Prop subscription: boolean = false;
  onCommit: (data: AppSettings, identity?: SubscriptionIdentity) => void = (_data: AppSettings): void => {};
  @State private userAgent: string = '';
  @State private testUrl: string = '';
  @State private timeout: string = '';
  @State private concurrency: string = '';
  @State private mtu: string = '';
  @StorageLink('hdyLanguage') private language: string = 'system';
  @State private stackName: string = 'gvisor';
  @State private ranges: string[] = [];
  @State private rangeText: string = '';
  @State private showRanges: boolean = false;
  @State private errorText: string = '';
  @State private identity: SubscriptionIdentity = defaultIdentity();
  @State private working: boolean = false;
  @State private loaded: boolean = false;
  private savedSeed: string = '';
  private gone: boolean = false;

  aboutToDisappear(): void {
    this.gone = true;
  }

  aboutToAppear(): void {
    this.gone = false;
    this.userAgent = this.config.userAgent ?? '';
    this.testUrl = this.config.testUrl;
    this.timeout = this.config.timeoutMs.toString();
    this.concurrency = this.config.concurrency.toString();
    this.mtu = this.config.mtu.toString();
    this.stackName = this.config.tunImplementation ?? 'gvisor';
    this.ranges = this.config.tunExcludeRanges?.slice() ?? [];
    if (this.subscription) {
      this.readIdentity();
    }
  }

  private async readIdentity(): Promise<void> {
    this.errorText = '';
    this.working = true;
    try {
      this.identity = await loadIdentity(this.getUIContext().getHostContext() as common.UIAbilityContext);
      this.savedSeed = this.identity.seed;
      this.loaded = true;
    } catch {
      this.errorText = '无法读取设备标识，请重试';
    } finally {
      this.working = false;
    }
  }

  private async newSeed(): Promise<void> {
    this.errorText = '';
    this.working = true;
    try {
      this.identity.seed = await makeSubscriptionSeed();
    } catch {
      this.errorText = '无法生成设备标识，可以手动填写';
    } finally {
      this.working = false;
    }
  }

  private resetSeed(): void {
    this.getUIContext().showAlertDialog({
      title: '重新生成设备标识？',
      message: '保存后，订阅服务可能将这台手机识别为新设备。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '生成', action: (): void => { this.newSeed(); } }
    });
  }

  private async copySeed(): Promise<void> {
    try {
      await copyProfileText(this.identity.enabled ? this.identity.seed : this.savedSeed);
      this.getUIContext().getPromptAction().showToast({ message: '已复制设备标识' });
    } catch {
      this.errorText = '复制失败，请重试';
    }
  }

  private text(zh: string, en: string): string {
    return useEnglish(this.language) ? en : zh;
  }

  private addRange(): boolean {
    const entry = this.rangeText.trim().toLowerCase();
    if (!validTunnelRange(entry)) {
      this.errorText = this.text('请填写 IP 或 CIDR，不能排除整个地址族', 'Enter an IP address or CIDR with a prefix greater than 0.');
      return false;
    }
    if (this.ranges.some((item: string): boolean => item.replace(/^!/, '').toLowerCase() === entry)) {
      this.errorText = this.text('该网段已存在', 'This range already exists.');
      return false;
    }
    if (this.ranges.length >= 256) {
      this.errorText = this.text('最多排除 256 个网段', 'You can exclude up to 256 ranges.');
      return false;
    }
    this.errorText = '';
    this.ranges = this.ranges.concat(entry);
    this.rangeText = '';
    return true;
  }

  private commit(): void {
    const next = copySettings(this.config);
    if (this.inbound) {
      next.mtu = Number(this.mtu);
      if (!this.config.killSwitch && this.rangeText.trim() && !this.addRange()) {
        return;
      }
      next.tunImplementation = this.stackName;
      next.tunExcludeRanges = this.ranges.slice();
    } else if (this.subscription) {
      next.userAgent = this.userAgent;
    } else if (this.advanced) {
      next.timeoutMs = Number(this.timeout);
      next.concurrency = Number(this.concurrency);
    } else {
      next.testUrl = this.testUrl.trim();
    }
    this.errorText = validateSettings(next, this.selfBundle);
    if (!this.errorText) {
      if (this.subscription) {
        if (!this.loaded || this.working) {
          return;
        }
        next.userAgent = this.userAgent.trim();
        const identity: SubscriptionIdentity = {
          enabled: this.identity.enabled, perHost: this.identity.perHost,
          seed: this.identity.enabled ? this.identity.seed.trim() : this.savedSeed
        };
        if (!validIdentity(identity)) {
          this.errorText = '设备标识需为 1–256 个可见 ASCII 字符，不能包含空格';
          return;
        }
        this.onCommit(next, identity);
        return;
      }
      const stack = experimentalStack(this.config, next);
      if (stack) {
        const baseline = JSON.stringify(this.config);
        this.getUIContext().showAlertDialog({
          title: this.text('启用实验网络栈？', 'Enable experimental stack?'),
          message: stack + this.text(' 仍处于实验阶段，切换时可能短暂断网。若无法联网，请在入站设置中切回 gVisor。',
            ' is experimental. Switching may interrupt traffic. If it fails, switch back to gVisor in Inbound.'),
          primaryButton: { value: this.text('取消', 'Cancel'), action: (): void => {} },
          secondaryButton: { value: this.text('确认启用', 'Enable'), action: (): void => {
            if (!this.gone && baseline === JSON.stringify(this.config) && stack === this.stackName) {
              this.onCommit(next);
            }
          } }
        });
        return;
      }
      this.onCommit(next);
    }
  }

  @Builder
  identityRows() {
    if (this.working) {
      LoadingProgress().width(24).height(24).color($r('app.color.ui_accent'))
    } else if (!this.loaded) {
      Button('重试')
        .height(44).fontSize(15).padding({ left: 16, right: 16 })
        .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_container'))
        .onClick((): void => { this.readIdentity(); })
    } else {
      Column({ space: 6 }) {
        HdySetting({
          icon: $r('sys.symbol.phone_fill'), label: '发送设备标识（HWID）',
          summary: '仅在下载 HTTPS 订阅时发送。首次开启会生成随机标识。',
          switchRow: true, checked: this.identity.enabled,
          onSwitch: (value: boolean): void => {
            this.identity.enabled = value;
            if (value && !this.identity.seed) {
              this.newSeed();
            }
          }
        }).id('hdy-hwid-enabled')
        if (this.identity.enabled) {
          HdySetting({
            icon: $r('sys.symbol.lock_shield'), label: '每个域名使用独立标识',
            summary: this.identity.perHost ? '根据下方标识为各域名生成不同的值。' : '所有 HTTPS 订阅将收到相同的标识。',
            switchRow: true, checked: this.identity.perHost,
            onSwitch: (value: boolean): void => { this.identity.perHost = value; }
          }).id('hdy-hwid-per-host')
        }
        if (this.identity.enabled || this.savedSeed) {
          Row({ space: 8 }) {
            TextInput({ text: this.identity.enabled ? this.identity.seed : this.savedSeed, placeholder: '设备标识' })
              .id('hdy-hwid-value')
              .type(InputType.Password)
              .enableAutoFill(false)
              .maxLength(256)
              .height(50)
              .layoutWeight(1)
              .backgroundColor($r('app.color.ui_surface'))
              .enabled(this.identity.enabled)
              .onChange((s: string): void => { this.identity.seed = s; })
            Button('复制')
              .id('hdy-hwid-copy')
              .height(44).fontSize(15).padding({ left: 16, right: 16 })
              .fontColor($r('app.color.ui_accent'))
              .backgroundColor($r('app.color.ui_container'))
              .enabled(this.identity.enabled ? !!this.identity.seed : !!this.savedSeed)
              .onClick((): void => { this.copySeed(); })
          }
          .width('100%')
        }
        if (this.identity.enabled) {
          Button('重新生成')
            .id('hdy-hwid-regenerate')
            .height(44)
            .fontSize(15)
            .fontColor($r('app.color.ui_accent'))
            .backgroundColor(Color.Transparent)
            .onClick((): void => this.resetSeed())
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
  }

  @Builder
  stackChoice() {
    Text(this.text('VPN 网络栈', 'VPN network stack')).fontSize(15).fontColor($r('app.color.ui_secondary'))
    HdyChoice({ options: TUN_STACKS, labels: useEnglish(this.language) ? ['sing15', 'Mixed', 'System', 'gVisor'] :
      ['sing15', '混合', '系统', 'gVisor'], choice: this.stackName,
      onPick: (key: string): void => {
        this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut }, (): void => {
          this.stackName = key;
        });
      } })
      .id('hdy-tun-stack')
    if (this.stackName !== 'gvisor') {
      Text(this.text('实验网络栈。连接失败时，请切回 gVisor。',
        'Experimental stack. Switch back to gVisor if the connection fails.'))
        .fontSize(14).fontColor($r('app.color.ui_secondary')).transition(TransitionEffect.OPACITY)
    }
  }

  @Builder
  routeRanges() {
    HdySetting({ label: this.text('排除网段', 'Excluded ranges'), icon: $r('sys.symbol.network_acceleration'),
      summary: this.config.killSwitch ? this.text('断网保护期间停用', 'Disabled by kill switch') :
        this.ranges.filter((value: string): boolean => !value.startsWith('!')).length + this.text(' 项已启用', ' enabled'),
      onOpen: (): void => {
        this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut }, (): void => {
          this.showRanges = !this.showRanges;
        });
      } })
      .id('hdy-tun-ranges')
      .enabled(!this.config.killSwitch)
    if (this.showRanges && !this.config.killSwitch) {
      Column({ space: 8 }) {
        Text(this.text('排除的地址绕过 VPN，不再经过分流规则。', 'Excluded addresses bypass the VPN and its routing rules.'))
          .fontSize(14).fontColor($r('app.color.ui_secondary'))
        ForEach(this.ranges, (item: string, index: number) => {
          Row({ space: 8 }) {
            Text(item.replace(/^!/, '')).fontSize(16).fontColor($r('app.color.ui_text')).layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: !item.startsWith('!') })
              .accessibilityText(this.text('排除 ', 'Exclude ') + item.replace(/^!/, ''))
              .id('hdy-tun-enable-' + index)
              .onChange((enabled: boolean): void => {
                const values = this.ranges.slice();
                values[index] = (enabled ? '' : '!') + item.replace(/^!/, '');
                this.ranges = values;
              })
            Button(this.text('删除', 'Delete')).fontSize(14).height(44).backgroundColor(Color.Transparent)
              .fontColor($r('app.color.ui_error')).id('hdy-tun-remove-' + index)
              .onClick((): void => {
                const values = this.ranges.slice();
                values.splice(index, 1);
                this.ranges = values;
              })
          }
          .width('100%')
        }, (item: string, index: number): string => item + '-' + index)
        HdyField({ label: this.text('IP 或 CIDR', 'IP or CIDR'), textValue: this.rangeText, hint: '192.168.10.0/24',
          onEdit: (text: string): void => { this.rangeText = text; } })
          .id('hdy-tun-address')
        Button(this.text('添加网段', 'Add range')).height(44).fontSize(15)
          .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_container'))
          .enabled(this.rangeText.trim().length > 0).id('hdy-tun-add')
          .onClick((): void => { this.addRange(); })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .transition(TransitionEffect.OPACITY)
    }
  }

  build() {
    Column({ space: 15 }) {
      if (this.inbound) {
        this.stackChoice()
        this.routeRanges()
        HdyField({ label: this.text('MTU（1280–1500 字节）', 'MTU (1280–1500 bytes)'), textValue: this.mtu, numeric: true,
          onEdit: (s: string): void => { this.mtu = s; } })
      } else if (this.subscription) {
        HdyField({ label: '订阅 User-Agent', textValue: this.userAgent, multiple: true,
          hint: '留空使用默认值', onEdit: (s: string): void => { this.userAgent = s; } })
          .id('hdy-setting-user-agent')
        this.identityRows()
      } else if (this.advanced) {
        HdyField({ label: '测速超时（1000–30000 毫秒）', textValue: this.timeout, numeric: true,
          onEdit: (s: string): void => { this.timeout = s; } })
        HdyField({ label: '并发测速数（1–16）', textValue: this.concurrency, numeric: true,
          onEdit: (s: string): void => { this.concurrency = s; } })
      } else {
        HdyField({ label: '连接测试 URL', textValue: this.testUrl, hint: 'HTTPS', multiple: true,
          onEdit: (s: string): void => { this.testUrl = s; } })
      }
      if (this.errorText.length > 0) {
        Text(this.errorText).fontSize(14).fontColor($r('app.color.ui_error'))
      }
      Button(this.text('确定', 'Save'))
        .id('hdy-setting-save')
        .enabled(!this.subscription || (this.loaded && !this.working))
        .width('100%')
        .height(48)
        .fontColor($r('app.color.ui_control'))
        .backgroundColor($r('app.color.ui_accent'))
        .onClick((): void => this.commit())
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
