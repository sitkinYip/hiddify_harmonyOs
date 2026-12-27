import { common, bundleManager } from '@kit.AbilityKit';
import { batteryInfo } from '@kit.BasicServicesKit';
import { accessibility } from '@kit.AccessibilityKit';
import { i18n } from '@kit.LocalizationKit';
import { appStamp, suggestedRegion } from './ReleaseInfo';

export interface BuildInfo {
  version: string;
  code: number;
  revision: string;
}

export function buildInfo(context: common.UIAbilityContext): BuildInfo {
  const data: BuildInfo = { version: '', code: 0, revision: '' };
  try {
    const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
    data.version = info.versionName;
    data.code = info.versionCode;
    data.revision = appStamp(context.resourceManager.getStringByNameSync('hdy_build_revision'));
  } catch {
    // Unsigned trees and local archives may not have a revision.
  }
  return data;
}

export function localRegion(): string {
  try {
    return suggestedRegion(i18n.System.getSystemRegion(), i18n.System.getSystemLanguage(),
      -new Date().getTimezoneOffset());
  } catch {
    return 'other';
  }
}

export function useEnglish(choice: string): boolean {
  if (choice !== 'system') {
    return choice === 'en';
  }
  try {
    return !i18n.System.getSystemLanguage().toLowerCase().startsWith('zh');
  } catch {
    return false;
  }
}

const MODE_NAMES: Record<string, string> = {
  '最低延迟': 'Lowest latency', '保持稳定': 'Most stable', '负载均衡': 'Load balancing', '首个可用': 'First available',
  '游戏': 'Gaming', '流媒体': 'Streaming', '最高带宽': 'Highest bandwidth', '固定首个': 'First',
  '自动节点池': 'Automatic pool', '固定节点池': 'Fixed pool', '轮询': 'Round robin',
  '一致性哈希': 'Consistent hashing', '会话保持': 'Sticky sessions',
  '测速中': 'Testing', '无响应': 'No response', '测延迟': 'Test latency', '未测速': 'Untested'
};

// Call only with built-in labels, never with a user-supplied profile or node.
export function localizedMode(label: string, language: string): string {
  return useEnglish(language) ? MODE_NAMES[label] ?? label : label;
}

export async function openPage(context: common.UIAbilityContext, url: string): Promise<boolean> {
  try {
    await context.openLink(url);
    return true;
  } catch {
    return false;
  }
}

export class MotionPreference {
  private timer: number = -1;
  private visible: boolean = false;
  private callback?: (active: boolean) => void;
  private reduced: boolean = false;
  private onChange = (reduced: boolean): void => {
    this.reduced = reduced;
    this.refresh();
  };

  start(callback: (active: boolean) => void, visible: boolean): void {
    this.callback = callback;
    try {
      accessibility.onAnimationReduceStateChange(this.onChange);
    } catch {
      // The foreground refresh also reads the system setting.
    }
    this.display(visible);
  }

  display(visible: boolean): void {
    this.visible = visible;
    if (visible) {
      try {
        this.reduced = accessibility.isAnimationReduceEnabledSync();
      } catch {
        this.reduced = false;
      }
    }
    this.refresh();
  }

  private refresh(): void {
    clearTimeout(this.timer);
    const active = this.visible && !this.reduced;
    let enough = true;
    if (active && canIUse('SystemCapability.PowerManager.BatteryManager.Core')) {
      try {
        const level = batteryInfo.batterySOC;
        enough = level < 0 || level >= 5;
      } catch {
        enough = true;
      }
      this.timer = setTimeout((): void => this.refresh(), 60000);
    }
    this.callback?.(active && enough);
  }

  stop(): void {
    this.callback = undefined;
    this.visible = false;
    clearTimeout(this.timer);
    try {
      accessibility.offAnimationReduceStateChange(this.onChange);
    } catch {
      // The optional subscription was not installed.
    }
  }
}
