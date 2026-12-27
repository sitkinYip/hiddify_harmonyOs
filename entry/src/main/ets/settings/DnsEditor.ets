import { AppSettings, copySettings, DNS_KEYS, DNS_STRATEGIES, normalizeDnsStrategy, validDns,
  DIRECT_DNS, REMOTE_DNS, setRegionalDns } from './SettingsStore';
import { HdyField, HdySetting } from './SettingsWidgets';

const LABELS: string[] = ['Cloudflare', 'Google', 'Quad9', '阿里 DNS', 'DNSPod'];
const REMOTE_KEYS: string[] = REMOTE_DNS.concat(DNS_KEYS);
const DIRECT_KEYS: string[] = ['region'].concat(DIRECT_DNS).concat(DNS_KEYS);

function dnsOptions(keys: string[]): SelectOption[] {
  return keys.concat('custom').map((key: string): SelectOption => {
    const alias = DNS_KEYS.indexOf(key);
    if (alias >= 0) {
      return { value: LABELS[alias] };
    }
    if (key === 'region') {
      return { value: '跟随地区' };
    }
    if (key === 'local') {
      return { value: '系统 DNS' };
    }
    if (key === 'custom') {
      return { value: '自定义' };
    }
    return { value: key.replace('https://', 'HTTPS ').replace('/dns-query', '')
      .replace('udp://', 'UDP ').replace('tcp://', 'TCP ') };
  });
}

const REMOTE_OPTIONS: SelectOption[] = dnsOptions(REMOTE_KEYS);
const DIRECT_OPTIONS: SelectOption[] = dnsOptions(DIRECT_KEYS);

const STRATEGY_LABELS: Record<string, string> = {
  'auto': '自动', 'prefer_ipv6': '优先 IPv6', 'prefer_ipv4': '优先 IPv4',
  'ipv4_only': '仅 IPv4', 'ipv6_only': '仅 IPv6'
};
const STRATEGIES: SelectOption[] = DNS_STRATEGIES.map((key: string): SelectOption => {
  return { value: STRATEGY_LABELS[key] };
});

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
  @State private regional: boolean = false;
  @State private fallback: boolean = false;
  @State private customRemote: boolean = false;
  @State private customDirect: boolean = false;
  @State private error: string = '';

  aboutToAppear(): void {
    this.remote = this.config.dns;
    this.direct = this.config.directDns ?? 'alidns';
    this.remoteStrategy = normalizeDnsStrategy(this.config.dnsStrategy);
    this.directStrategy = normalizeDnsStrategy(this.config.directDnsStrategy);
    this.fake = this.config.fakeDns ?? false;
    this.split = this.config.splitDns ?? false;
    this.fallback = this.config.dnsFallback ?? false;
    this.regional = this.config.regionalDns ?? false;
    this.customRemote = !REMOTE_KEYS.includes(this.remote);
    this.customDirect = !DIRECT_KEYS.includes(this.direct);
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
      this.regional = false;
    } else {
      this.remote = text;
    }
  }

  private address(domestic: boolean): string {
    return domestic ? this.direct : this.remote;
  }

  private custom(domestic: boolean): boolean {
    return domestic ? this.customDirect : this.customRemote;
  }

  private selected(domestic: boolean): number {
    const keys = domestic ? DIRECT_KEYS : REMOTE_KEYS;
    if (domestic && this.regional) {
      return 0;
    }
    return this.custom(domestic) ? keys.length : keys.indexOf(this.address(domestic));
  }

  private pick(domestic: boolean, index: number): void {
    const value = (domestic ? DIRECT_KEYS : REMOTE_KEYS)[index] ?? '';
    this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut }, (): void => {
      if (domestic) {
        this.customDirect = !value;
      } else {
        this.customRemote = !value;
      }
      if (value === 'region') {
        const next = copySettings(this.config);
        next.regionalDns = true;
        setRegionalDns(next, next.routeRegion ?? 'cn');
        this.direct = next.directDns ?? 'alidns';
        this.regional = true;
        this.error = '';
      } else {
        this.update(domestic, value);
      }
    });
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
    if (this.fallback || this.config.dnsFallback !== undefined) {
      next.dnsFallback = this.fallback;
    }
    if (this.split) {
      next.directDns = this.direct.trim();
      if (this.regional || this.config.regionalDns !== undefined) {
        next.regionalDns = this.regional;
      }
    }
    if (!validDns(next.dns) || !validDns(next.directDns ?? 'alidns')) {
      this.error = '请输入有效的 IP、UDP、TCP、TLS、QUIC 或 HTTPS 地址';
      return;
    }
    this.onCommit(next);
  }

  @Builder
  resolver(domestic: boolean) {
    Row({ space: 12 }) {
      Text(domestic ? '直连 DNS' : '远程 DNS').fontColor($r('app.color.ui_text')).fontSize(17).layoutWeight(1)
      Select(domestic ? DIRECT_OPTIONS : REMOTE_OPTIONS)
        .id(domestic ? 'hdy-dns-direct' : 'hdy-dns-remote')
        .selected(this.selected(domestic))
        .value((domestic ? DIRECT_OPTIONS : REMOTE_OPTIONS)[this.selected(domestic)].value)
        .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_surface'))
        .constraintSize({ minHeight: 44, maxWidth: '68%' })
        .accessibilityDescription(domestic ? '直连 DNS' : '远程 DNS')
        .onSelect((i: number): void => this.pick(domestic, i))
    }
    .width('100%').constraintSize({ minHeight: 60 }).padding({ left: 4, right: 4 })
    if (this.custom(domestic)) {
      HdyField({ label: 'IP、UDP、TCP、TLS、QUIC 或 HTTPS', textValue: this.address(domestic), hint: 'tcp://1.1.1.1:53',
        onEdit: (text: string): void => this.update(domestic, text) })
        .id(domestic ? 'hdy-dns-direct-input' : 'hdy-dns-remote-input')
        .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 8 })))
    } else if (domestic && this.regional) {
      Text(this.direct === 'alidns' ? '阿里 DNS · 223.5.5.5' : this.direct)
        .fontSize(14).fontColor($r('app.color.ui_secondary')).padding({ left: 4, right: 4 })
    }
    if (this.address(domestic) === 'local') {
      Text('系统 DNS 使用当前网络解析，查询不经过代理。')
        .fontSize(14).fontColor($r('app.color.ui_secondary')).padding({ left: 4, right: 4 })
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
        switchRow: true, checked: this.split, summary: '直连域名使用直连 DNS，其余使用远程 DNS',
        onSwitch: (next: boolean): void => {
          this.error = '';
          this.getUIContext().animateTo({ duration: 190, curve: Curve.EaseOut }, (): void => { this.split = next; });
        } }).id('hdy-dns-split')
      if (this.split) {
        Column({ space: 6 }) {
          this.resolver(true)
        }.width('100%').transition(TransitionEffect.OPACITY)
      }
      HdySetting({ label: '预设 DNS 自动回退', icon: $r('sys.symbol.arrow_clockwise'),
        switchRow: true, checked: this.fallback,
        summary: '使用公共备用解析器，可能切换到明文 DNS。系统和自定义地址除外。',
        onSwitch: (next: boolean): void => { this.fallback = next; } }).id('hdy-dns-fallback')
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
