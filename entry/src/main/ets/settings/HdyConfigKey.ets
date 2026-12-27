import { copyProfileText } from '../profiles/ProfileOutput';
import { protectCommand } from '../profiles/ProfileProtection';
import { HdySetting } from './SettingsWidgets';
import { useEnglish } from './Experience';

@Component
export struct HdyConfigKey {
  @StorageProp('hdyLanguage') private language: string = 'system';
  @State private publicValue: string = '';
  @State private loading: boolean = false;
  @State private failed: boolean = false;
  @State private diagnostic: string = '';
  private active: boolean = false;

  aboutToAppear(): void {
    this.active = true;
  }

  aboutToDisappear(): void {
    this.active = false;
  }

  private async displayKey(): Promise<void> {
    if (this.loading) {
      return;
    }
    if (this.publicValue) {
      let message = useEnglish(this.language) ? 'Public key copied' : '已复制配置公钥';
      try {
        await copyProfileText(this.publicValue);
      } catch {
        message = useEnglish(this.language) ? 'Could not copy. Try again.' : '复制失败，请重试';
      }
      try {
        this.getUIContext().getPromptAction().showToast({ message: message });
      } catch {
        // The page may have been dismissed during the clipboard write.
      }
      return;
    }
    this.failed = false;
    this.loading = true;
    try {
      const key = await protectCommand('profileKey', '');
      if (this.active && key.kind === 'public') {
        this.publicValue = key.text ?? '';
      }
    } catch (reason) {
      const status = (reason as Error).message;
      this.diagnostic = /^\d{1,2}\/-?\d{1,10}$/.test(status) ? status : '0/0';
      this.failed = true;
    } finally {
      this.loading = false;
    }
  }

  build() {
    Column({ space: 6 }) {
      HdySetting({ label: useEnglish(this.language) ? 'Profile encryption public key' : '配置加密公钥',
        icon: $r('sys.symbol.lock'),
        summary: useEnglish(this.language) ?
          (this.publicValue ? 'Copy' : this.loading ? 'Verifying' : this.failed ? 'Retry' : 'View') :
          (this.publicValue ? '复制' : this.loading ? '正在验证' : this.failed ? '重试' : '查看'),
        onOpen: (): void => { this.displayKey(); } }).id('hdy-setting-config-key')
      if (this.publicValue) {
        Column({ space: 8 }) {
          Text(this.publicValue).fontFamily('monospace').fontSize(15).wordBreak(WordBreak.BREAK_ALL)
            .fontColor($r('app.color.ui_text')).id('hdy-config-public')
            .onClick((): void => { this.displayKey(); })
          Text(useEnglish(this.language) ?
            'Give this key to your provider to encrypt profiles for this device. Uninstalling requires reissue.' :
            '把公钥交给服务商，即可接收为本机加密的配置。卸载应用后需重新签发。')
            .fontSize(13).fontColor($r('app.color.ui_secondary'))
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding({ left: 14, right: 14, bottom: 12 })
        .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -6 })))
      } else if (this.failed) {
        Text(useEnglish(this.language) ? 'Verification failed. Retry (' + this.diagnostic + ')' :
          '无法验证配置公钥，请重试（' + this.diagnostic + '）')
          .id('hdy-config-key-error').fontSize(14).fontColor($r('app.color.ui_error'))
      }
    }
    .width('100%')
    .animation({ duration: 200, curve: Curve.EaseOut })
  }
}
