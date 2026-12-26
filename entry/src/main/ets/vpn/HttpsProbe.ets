import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { TUN_ADDRESS, TUN_ADDRESS6 } from './VpnChannel';

const TARGETS: string[] = ['https://cp.cloudflare.com/generate_204', 'https://www.gstatic.com/generate_204'];

export interface TunnelStats {
  up: number;
  down: number;
  answered: number;
}

function tunnelSource(address: string): boolean {
  const ip = address.toLowerCase();
  return ip === TUN_ADDRESS || ip === '::ffff:' + TUN_ADDRESS || ip === TUN_ADDRESS6 ||
    /^fdfe:dcba:9876:0{1,4}:0{1,4}:0{1,4}:0{1,4}:0{0,3}1$/.test(ip);
}

// getDefaultNet() describes a physical network on HarmonyOS. Inspect the
// actual HTTPS connection instead. Never use the extension's protected process.
export class HttpsProbe {
  private active?: http.HttpRequest;
  private allowV6: boolean;
  private cancelled: boolean = false;
  private checkPort: (port: number) => void;
  private finish?: (result: boolean) => void;
  private port: number = 0;
  private timer: number = -1;

  constructor(checkPort: (port: number) => void, allowV6: boolean = true) {
    this.checkPort = checkPort;
    this.allowV6 = allowV6;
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

  async run(complete: (detail: string, bypass: boolean) => void): Promise<void> {
    let detail = 'HTTPS 检测失败，请检查网络或更换节点';
    let bypass = false;
    for (const target of TARGETS) {
      if (this.cancelled) {
        return;
      }
      try {
        const request = http.createHttp();
        this.active = request;
        const response = await request.request(target, {
          method: http.RequestMethod.GET,
          usingProtocol: http.HttpProtocol.HTTP1_1,
          addressFamily: target === TARGETS[0] ? http.AddressFamily.ONLY_V4 : http.AddressFamily.ONLY_V6,
          usingCache: false,
          reuseConnections: false,
          usingProxy: false,
          maxRedirects: 0,
          readTimeout: 6000,
          connectTimeout: 4500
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
        const family = source.includes('*') ? 'masked' : (source.includes(':') ? 'v6' : 'v4');
        hilog.info(0, 'Hiddify', 'HTTPS status=%{public}d family=%{public}s source=%{public}s tunnelReply=%{public}d',
          response.responseCode, family, matched ? 'vpn' : (source ? 'other' : 'unknown'), confirmed ? 1 : 0);
        // A successful HTTP exchange on either physical interface is fatal,
        // even if the other family returned a valid response via the tunnel.
        if (!confirmed || (source && !matched)) {
          detail = source ? '检测流量未通过 VPN，请重新连接' : '无法确认流量经过 VPN，请重试';
          bypass = !!source && !matched;
          break;
        }
        if (!this.allowV6 && target === TARGETS[1]) {
          detail = 'IPv6 已关闭，但仍有 IPv6 流量通过';
          bypass = true;
          break;
        }
        if (response.responseCode === 204) {
          detail = '';
        }
      } catch {
        hilog.warn(0, 'Hiddify', 'VPN HTTPS check failed');
      } finally {
        this.destroyRequest();
      }
    }
    if (!this.cancelled) {
      complete(detail, bypass);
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
