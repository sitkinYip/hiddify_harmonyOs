import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { TUN_ADDRESS, TUN_ADDRESS6 } from './VpnChannel';

const TARGETS: string[] = ['https://cp.cloudflare.com/generate_204', 'https://www.gstatic.com/generate_204'];

export interface TunnelStats {
  up: number;
  down: number;
  answered: number;
  autoMember?: number;
  autoCountry?: number;
  profileRevision?: number;
}

function tunnelSource(address: string): boolean {
  const ip = address.toLowerCase();
  return ip === TUN_ADDRESS || ip === '::ffff:' + TUN_ADDRESS || ip === TUN_ADDRESS6 ||
    /^fdfe:dcba:9876:0{1,4}:0{1,4}:0{1,4}:0{1,4}:0{0,3}1$/.test(ip);
}

// getDefaultNet() describes a physical network on HarmonyOS. Inspect the
// actual HTTPS connection instead. Never use the extension's protected process.
export class HttpsProbe {
  // Only a whitelisted category may leave the probe for persistent diagnostics.
  issue: string = '';
  private active?: http.HttpRequest;
  private allowV6: boolean;
  private systemDns: boolean;
  private cancelled: boolean = false;
  private checkPort: (port: number) => void;
  private finish?: (result: boolean) => void;
  private port: number = 0;
  private timer: number = -1;

  constructor(checkPort: (port: number) => void, allowV6: boolean = true, systemDns: boolean = false) {
    this.checkPort = checkPort;
    this.allowV6 = allowV6;
    this.systemDns = systemDns;
  }

  private verify(port: number): Promise<boolean> {
    if (!Number.isInteger(port) || port <= 0 || port > 65535) {
      return Promise.resolve(false);
    }
    return new Promise<boolean>((resolve) => {
      this.port = port;
      this.finish = resolve;
      this.timer = setTimeout(() => this.reply(-port), 1500);
      this.checkPort(port);
    });
  }

  reply(port: number): void {
    if (this.finish && Math.abs(port) === this.port) {
      clearTimeout(this.timer);
      this.finish(port > 0);
      this.finish = undefined;
    }
  }

  async run(complete: (detail: string, bypass: boolean, partial: string) => void): Promise<void> {
    let detail = 'HTTPS 检测失败，请检查网络或更换节点';
    let bypass = false;
    let ok4: boolean = false;
    let ok6: boolean = false;
    // Cross-check a single missing family against the other pinned endpoint.
    // A retry must never hide a bypass or a missing reply on the local port.
    for (let attempt = 0; attempt < 3; attempt++) {
      if (attempt === 2 && (!this.allowV6 || ok4 === ok6)) {
        break;
      }
      const ipv6: boolean = attempt === 1 || (attempt === 2 && ok4);
      // Some physical resolvers return an unreachable AAAA for gstatic.
      // Keep the selected resolver and prefer the endpoint just verified on v4.
      const preferSame = this.systemDns && ok4 && this.allowV6;
      const google: boolean = attempt === 1 ? !preferSame : (attempt === 2 && (preferSame || !ok4));
      const endpoint = google ? 'google' : 'cloudflare';
      const start = Date.now();
      if (this.cancelled) {
        return;
      }
      try {
        const request = http.createHttp();
        this.active = request;
        const response: http.HttpResponse = await request.request(TARGETS[google ? 1 : 0], {
          method: http.RequestMethod.GET,
          usingProtocol: http.HttpProtocol.HTTP1_1,
          addressFamily: ipv6 ? http.AddressFamily.ONLY_V6 : http.AddressFamily.ONLY_V4,
          usingCache: false,
          reuseConnections: false,
          usingProxy: false,
          maxRedirects: 0,
          readTimeout: attempt === 2 ? 8500 : 6000,
          connectTimeout: attempt === 2 ? 7500 : 4500
        });
        if (this.cancelled) {
          return;
        }
        const source = response.connectionExtraInfo?.localAddress ?? '';
        const matched = tunnelSource(source);
        const port = response.connectionExtraInfo?.localPort ?? 0;
        const confirmed = await this.verify(port);
        if (this.cancelled) {
          return;
        }
        const isV6 = source.includes(':') && !source.toLowerCase().startsWith('::ffff:');
        const family = !source ? 'unknown' : (isV6 ? 'v6' : 'v4');
        hilog.info(0, 'Hiddify', 'HTTPS status=%{public}d family=%{public}s source=%{public}s tunnelReply=%{public}d ' +
          'endpoint=%{public}s ms=%{public}d', response.responseCode, family, matched ? 'vpn' :
          (source ? 'other' : 'unknown'), confirmed ? 1 : 0, endpoint, Date.now() - start);
        // A successful HTTP exchange on either physical interface is fatal,
        // even if the other family returned a valid response via the tunnel.
        if (!confirmed || (source && !matched)) {
          bypass = !!source && !matched;
          this.issue = bypass ? 'bypass' : 'unconfirmed';
          detail = bypass ? '检测流量未通过 VPN，请重新连接' : '无法确认流量经过 VPN，请重试';
          break;
        }
        if (matched && ipv6 !== isV6) {
          detail = 'HTTPS 回包地址族不符，请重试';
          break;
        }
        if (!this.allowV6 && ipv6) {
          detail = 'IPv6 已关闭，但仍有 IPv6 流量通过';
          bypass = true;
          break;
        }
        if (response.responseCode === 204) {
          ok4 = ok4 || !ipv6;
          ok6 = ok6 || ipv6;
          detail = '';
        }
      } catch (err) {
        if (!this.cancelled) {
          const code = (err as BusinessError).code;
          hilog.warn(0, 'Hiddify', 'HTTPS failure family=%{public}s endpoint=%{public}s code=%{public}d ms=%{public}d',
            ipv6 ? 'v6' : 'v4', endpoint, Number.isInteger(code) ? code : 0, Date.now() - start);
        }
      } finally {
        this.destroyRequest();
      }
    }
    if (!this.cancelled) {
      const partial = !detail && this.allowV6 && ok4 !== ok6 ? (ok4 ? 'IPv6' : 'IPv4') + ' 暂时不可用' : '';
      if (partial) {
        this.issue = ok4 ? 'ipv6' : 'ipv4';
      }
      complete(detail, bypass, partial);
    }
  }

  cancel(): void {
    this.cancelled = true;
    this.reply(-this.port);
    this.destroyRequest();
  }

  private destroyRequest(): void {
    try {
      this.active?.destroy();
    } catch {
      // A cancelled request may already be closed.
    }
    this.active = undefined;
  }
}
