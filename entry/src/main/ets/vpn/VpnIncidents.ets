import { fileIo } from '@kit.CoreFileKit';
import { SessionEvent } from '../profiles/Journal';

// A card can fail before the page or even the native journal exists. Only
// numeric times and stable indices into this append-only list go to disk.
const LABELS: string[] = [
  'VPN 状态通知已移除', 'VPN 连接失败', 'VPN 扩展无响应', 'VPN 启动超时', '等待 VPN 授权超时',
  '卡片启动超时', '连接验证超时', 'HTTPS 检测失败', '检测流量未通过 VPN', '无法确认流量经过 VPN',
  '未获得 VPN 授权', 'VPN 扩展启动失败', '核心已停止接收流量', 'Go 核心启动失败',
  '无法监测应用进程', 'VPN 停止超时', 'VPN 停止失败', '本地代理启动超时', '已有 VPN 连接',
  '无法接收连接指令', '连接链式代理服务超时', 'VPN 扩展连接已中断',
  'VPN 扩展意外退出', 'VPN 扩展再次退出', 'VPN 恢复超时'
];
const LIMIT = 16;

interface Incident {
  at: number;
  code: number;
}

function event(item: Incident): SessionEvent {
  return { id: -item.at - 1, at: item.at, kind: item.code === 0 ? 0 : 7, level: item.code === 0 ? 3 : 4,
    source: 1, message: LABELS[item.code] };
}

export class VpnIncidents {
  private path: string = '';
  private items: Incident[] = [];
  onRecord?: (row: SessionEvent) => void;

  get rows(): SessionEvent[] {
    return this.items.map(event);
  }

  open(dir: string): void {
    if (!dir || this.path) {
      return;
    }
    this.path = dir + '/hdy-vpn-incidents.json';
    try {
      const raw = fileIo.readTextSync(this.path);
      const rows = JSON.parse(raw) as Incident[];
      if (Array.isArray(rows) && rows.length <= LIMIT) {
        this.items = rows.filter((row: Incident): boolean => !!row && Number.isSafeInteger(row.at) &&
          row.at > 0 && row.at <= (Date.now() + 60000) * 1000 && Number.isInteger(row.code) &&
          row.code >= 0 && row.code < LABELS.length).map((row: Incident): Incident => {
          return { at: row.at, code: row.code };
        });
      }
    } catch {
      // No previous incidents, or diagnostics unavailable.
    }
  }

  failure(detail: string): void {
    const code = LABELS.findIndex((label: string, i: number): boolean => i > 1 && detail.startsWith(label));
    this.add(code < 0 ? 1 : code);
  }

  noticeLost(): void {
    this.add(0);
  }

  clear(): void {
    this.items = [];
    try {
      fileIo.unlinkSync(this.path);
    } catch {
      // The journal's clear timestamp also suppresses older rows.
    }
  }

  private add(code: number): void {
    const item: Incident = { at: Math.max(Date.now() * 1000, (this.items[0]?.at ?? 0) + 1), code: code };
    this.items = [item].concat(this.items.slice(0, LIMIT - 1));
    try {
      const file = fileIo.openSync(this.path, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
      try {
        fileIo.writeSync(file.fd, JSON.stringify(this.items));
      } finally {
        fileIo.closeSync(file);
      }
    } catch {
      // A missing or read-only journal must never delay recovery.
    }
    this.onRecord?.(event(item));
  }
}
