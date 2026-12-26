import { AppSettings, copySettings, DNS_KEYS, DNS_STRATEGIES, normalizeDnsStrategy, validDns } from './SettingsStore';
import { HdyField, HdySetting } from './SettingsWidgets';

const OPTIONS: SelectOption[] = [
  { value: 'Cloudflare' }, { value: 'Google' }, { value: 'Quad9' },
  { value: '阿里 DNS' }, { value: 'DNSPod' }, { value: '自定义' }
];

const STRATEGY_LABELS: Record<string, string> = {
  'auto': '自动', 'prefer_ipv6': '优先 IPv6', 'prefer_ipv4': '优先 IPv4',
  'ipv4_only': '仅 IPv4', 'ipv6_only': '仅 IPv6'
};
const STRATEGIES: SelectOption[] = DNS_STRATEGIES.map((key: string): SelectOption => {
  return { value: STRATEGY_LABELS[key] };
});

function indexOfDns(value: string): number {
  const index = DNS_KEYS.indexOf(value);
  return index < 0 ? DNS_KEYS.length : index;
}

@Component
export struct HdyDnsEditor {
  @Prop config: AppSettings;
  onCommit: (settings: AppSettings) => void = (): void => {};
  @State private remote: string = '';
  @State private direct: string = '';
  @State private remoteStrategy: string = 'auto';
  @State private directStrategy: string = 'auto';
  @State private fake: boolean = false;
  @State private split: boolean = false;
  @State private error: string = '';

  aboutToAppear(): void {
    this.remote = this.config.dns;
    this.direct = this.config.directDns ?? 'alidns';
    this.remoteStrategy = normalizeDnsStrategy(this.config.dnsStrategy);
    this.directStrategy = normalizeDnsStrategy(this.config.directDnsStrategy);
    this.fake = this.config.fakeDns ?? false;
    this.split = this.config.splitDns ?? false;
  }

  private selectStrategy(domestic: boolean, index: number): void {
    if (!this.config.ipv6 || (domestic && !this.split) || !DNS_STRATEGIES[index]) {
      return;
    }
    if (domestic) {
      this.directStrategy = DNS_STRATEGIES[index];
    } else {
      this.remoteStrategy = DNS_STRATEGIES[index];
    }
  }

  private update(domestic: boolean, text: string): void {
    this.error = '';
    if (domestic) {
      this.direct = text;
    } else {
      this.remote = text;
    }
  }

  private address(domestic: boolean): string {
    return domestic ? this.direct : this.remote;
  }

  private strategy(domestic: boolean): string {
    return domestic ? this.directStrategy : this.remoteStrategy;
  }

  private fakeHint(): string {
    if (this.config.final !== 'proxy') {
      return this.fake ? '默认出站为代理时生效。映射保存在本机，重连后沿用。' : '默认出站为代理时生效';
    }
    return this.fake ? '虚拟 IP 与域名的映射保存在本机，重连后沿用' : '未命中规则的代理域名返回虚拟 IP';
  }

  private commit(): void {
    const next = copySettings(this.config);
    next.dns = this.remote.trim();
    next.dnsStrategy = this.remoteStrategy;
    next.directDnsStrategy = this.directStrategy;
    next.fakeDns = this.fake;
    next.splitDns = this.split;
    if (this.split) {
      next.directDns = this.direct.trim();
    }
    if (!validDns(next.dns) || !validDns(next.directDns ?? 'alidns')) {
      this.error = '请输入完整的 HTTPS 地址，不能包含凭证、查询或片段';
      return;
    }
    this.onCommit(next);
  }

  @Builder
  resolver(domestic: boolean) {
    Row({ space: 12 }) {
      Text(domestic ? '直连 DNS' : '远程 DNS').fontColor($r('app.color.ui_text')).fontSize(17).layoutWeight(1)
      Select(OPTIONS)
        .id(domestic ? 'hdy-dns-direct' : 'hdy-dns-remote')
        .selected(indexOfDns(this.address(domestic))).value(OPTIONS[indexOfDns(this.address(domestic))].value)
        .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_surface'))
        .constraintSize({ minHeight: 44, maxWidth: '52%' })
        .accessibilityDescription(domestic ? '直连 DNS' : '远程 DNS')
        .onSelect((i: number): void => this.update(domestic, DNS_KEYS[i] ?? ''))
    }
    .width('100%').constraintSize({ minHeight: 60 }).padding({ left: 4, right: 4 })
    if (!DNS_KEYS.includes(this.address(domestic))) {
      HdyField({ label: 'DNS over HTTPS', textValue: this.address(domestic), hint: 'https://dns.example.com/dns-query',
        onEdit: (text: string): void => this.update(domestic, text) })
    }
    Row({ space: 12 }) {
      Text(domestic ? '直连解析优先级' : '远程解析优先级')
        .fontColor($r('app.color.ui_text')).fontSize(16).layoutWeight(1)
      Select(STRATEGIES)
        .id(domestic ? 'hdy-dns-direct-strategy' : 'hdy-dns-remote-strategy')
        .selected(DNS_STRATEGIES.indexOf(this.strategy(domestic)))
        .value(STRATEGY_LABELS[this.strategy(domestic)])
        .accessibilityDescription(domestic ? '直连解析优先级' : '远程解析优先级')
        .constraintSize({ minHeight: 44, maxWidth: '52%' })
        .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_surface'))
        .enabled(this.config.ipv6)
        .onSelect((i: number): void => this.selectStrategy(domestic, i))
    }
    .width('100%').constraintSize({ minHeight: 52 }).padding({ left: 4, right: 4 })
  }

  build() {
    Column({ space: 6 }) {
      if (!this.config.ipv6) {
        Text('IPv6 已关闭，当前仅用 IPv4。开启 IPv6 后恢复所选优先级。')
          .id('hdy-dns-ipv4-only')
          .fontSize(14).fontColor($r('app.color.ui_secondary')).padding({ left: 4, right: 4 })
      }
      this.resolver(false)
      HdySetting({ label: 'Fake DNS', icon: $r('sys.symbol.lock_shield'),
        switchRow: true, checked: this.fake,
        summary: this.fakeHint(),
        onSwitch: (next: boolean): void => { this.fake = next; } }).id('hdy-dns-fake')
      Divider().color($r('app.color.ui_divider'))
      HdySetting({ label: '按分流规则解析', icon: $r('sys.symbol.arrow_left_arrow_right'),
        switchRow: true, checked: this.split, summary: '直连域名使用直连 DNS，其余通过代理解析',
        onSwitch: (next: boolean): void => {
          this.error = '';
          this.split = next;
        } }).id('hdy-dns-split')
      if (this.split) {
        Column({ space: 6 }) {
          this.resolver(true)
        }.width('100%').transition(TransitionEffect.OPACITY)
      }
      if (this.error) {
        Text(this.error).fontSize(14).fontColor($r('app.color.ui_error'))
      }
      Button('保存').id('hdy-dns-save').height(48).width('100%').margin({ top: 12 })
        .fontColor($r('app.color.ui_control')).backgroundColor($r('app.color.ui_accent'))
        .onClick((): void => this.commit())
    }
    .width('100%').alignItems(HorizontalAlign.Start)
  }
}
