import { chainProvider, WARP_MODES } from './SettingsStore';
import { HdyProviderFields } from './ProviderFields';
import { REGION_KEYS as REGIONS } from './ProviderOptions';

// Hiddify App: lib/core/model/constants.dart. Hyperlink opens the browser only on tap.
export const WARP_TERMS: string = 'https://www.cloudflare.com/application/terms/';
export const WARP_PRIVACY: string = 'https://www.cloudflare.com/application/privacypolicy/';
export const PSIPHON_TERMS: string = 'https://psiphon.ca/en/license.html';
export const PSIPHON_PRIVACY: string = 'https://psiphon.ca/en/privacy.html';
const TUNNELS: string[] = ['自动', 'WireGuard', 'AmneziaWG', 'MASQUE'];

// Keep the choices in sync with PsiphonRegion in singbox_config_enum.dart.
const REGION_NAMES: string[] = ['自动', '奥地利', '澳大利亚', '比利时', '保加利亚', '加拿大', '瑞士', '捷克', '德国',
  '丹麦', '爱沙尼亚', '西班牙', '芬兰', '法国', '英国', '克罗地亚', '匈牙利', '爱尔兰', '印度', '意大利', '日本',
  '拉脱维亚', '荷兰', '挪威', '波兰', '葡萄牙', '罗马尼亚', '塞尔维亚', '瑞典', '新加坡', '斯洛伐克', '美国'];

function menuOptions(names: string[], codes: string[] = []): SelectOption[] {
  return names.map((name: string, index: number): SelectOption => {
    const option: SelectOption = { value: name };
    if (codes[index]) {
      option.icon = $rawfile('node-flags/' + codes[index].toLowerCase() + '.svg');
    }
    return option;
  });
}

interface ProviderOptions {
  entryHop: boolean;
  values: Record<string, string>;
  onValues: (data: Record<string, string>) => void;
  method: string;
  region: string;
  consent: string;
  onMethod: (method: string) => void;
  onRegion: (region: string) => void;
  onConsent: (provider: string) => void;
}

function isWarp(method: string): boolean {
  return chainProvider(method) === 'warp';
}

function accepted(method: string, consent: string): boolean {
  return !!consent && consent === chainProvider(method);
}

function consentText(method: string): string {
  return '我同意 ' + (isWarp(method) ? 'Cloudflare WARP' : 'Psiphon') + ' 的服务条款和隐私政策';
}

export function disclosure(method: string): string {
  if (!isWarp(method)) {
    return '连接时，Psiphon 会搜索可用服务器，代理流量会经过 Psiphon。';
  }
  const registration = method === 'warp_auto' ?
    '自动模式会比较三种协议，并按协议分别向 Cloudflare 注册设备。' : 'WARP 会向 Cloudflare 注册设备。';
  return registration + '注册信息会保存在应用私有目录中供下次使用。服务端记录失效或清除应用数据后，可能需要重新注册。代理流量会经过 Cloudflare。';
}

@Builder
export function HdyPsiphonRegion(region: string, choose: (value: string) => void) {
  Select(menuOptions(REGION_NAMES, REGIONS))
    .selected(REGIONS.indexOf(region))
    .value(REGION_NAMES[REGIONS.indexOf(region)] ?? region)
    .fontColor($r('app.color.ui_accent'))
    .backgroundColor($r('app.color.ui_surface'))
    .constraintSize({ minHeight: 44, maxWidth: '65%' })
    .id('hdy-chain-psiphon-region')
    .onSelect((i: number): void => {
      if (i >= 0 && i < REGIONS.length) {
        choose(REGIONS[i]);
      }
    })
}

@Builder
export function HdyChainProvider($$: ProviderOptions) {
  Column({ space: 10 }) {
    Row({ space: 10 }) {
      Text(isWarp($$.method) ? 'WARP 隧道' : '服务器地区')
        .layoutWeight(1)
        .fontSize(16)
        .fontColor($r('app.color.ui_text'))
      if (isWarp($$.method)) {
        Select(menuOptions(TUNNELS))
          .selected(WARP_MODES.indexOf($$.method))
          .value(TUNNELS[WARP_MODES.indexOf($$.method)])
          .fontColor($r('app.color.ui_accent'))
          .backgroundColor($r('app.color.ui_surface'))
          .constraintSize({ minHeight: 44 })
          .id('hdy-chain-warp-tunnel')
          .onSelect((i: number): void => {
            if (i >= 0 && i < WARP_MODES.length) {
              $$.onMethod(WARP_MODES[i]);
            }
          })
      } else {
        HdyPsiphonRegion($$.region, $$.onRegion)
      }
    }
    .width('100%')
    HdyProviderFields({ entryHop: $$.entryHop, method: $$.method, values: $$.values, onChange: $$.onValues })
    Text(disclosure($$.method))
      .fontSize(14)
      .fontColor($r('app.color.ui_secondary'))
    Row({ space: 24 }) {
      Hyperlink(isWarp($$.method) ? WARP_TERMS : PSIPHON_TERMS, '服务条款')
        .color($r('app.color.ui_accent'))
        .constraintSize({ minHeight: 44 })
        .id('hdy-chain-terms')
      Hyperlink(isWarp($$.method) ? WARP_PRIVACY : PSIPHON_PRIVACY, '隐私政策')
        .color($r('app.color.ui_accent'))
        .constraintSize({ minHeight: 44 })
        .id('hdy-chain-privacy')
    }
    Row({ space: 10 }) {
      Checkbox()
        .select(accepted($$.method, $$.consent))
        .selectedColor($r('app.color.ui_accent'))
        .accessibilityLevel('no')
        .focusable(false)
        .hitTestBehavior(HitTestMode.None)
      Text(consentText($$.method))
        .layoutWeight(1)
        .fontSize(15)
        .fontColor($r('app.color.ui_text'))
    }
    .width('100%')
    .constraintSize({ minHeight: 48 })
    .id('hdy-chain-consent')
    .accessibilityText((accepted($$.method, $$.consent) ? '已勾选，' : '未勾选，') + consentText($$.method))
    .onClick((): void => $$.onConsent(accepted($$.method, $$.consent) ? '' : chainProvider($$.method)))
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding({ left: 4, right: 4 })
}
