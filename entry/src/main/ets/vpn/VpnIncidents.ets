import { fileIo } from '@kit.CoreFileKit';
import { SessionEvent } from '../profiles/Journal';

// A card can fail before the page or even the native journal exists. Only
// numeric times, codes and validated process memory counters go to disk.
// Append only: indices are persisted across application upgrades.
const LABELS: string[] = [
  'VPN 状态通知已移除', 'VPN 连接失败', 'VPN 扩展无响应', 'VPN 启动超时', '等待 VPN 授权超时',
  '卡片启动超时', '连接验证超时', 'HTTPS 检测失败', '检测流量未通过 VPN', '无法确认流量经过 VPN',
  '未获得 VPN 授权', 'VPN 扩展启动失败', '核心已停止接收流量', 'Go 核心启动失败',
  '无法监测应用进程', 'VPN 停止超时', 'VPN 停止失败', '本地代理启动超时', '已有 VPN 连接',
  '无法接收连接指令', '连接链式代理服务超时', 'VPN 扩展连接已中断',
  'VPN 扩展意外退出', 'VPN 扩展再次退出', 'VPN 恢复超时',
  'VPN 扩展已重连，隧道验证通过',
  '系统已取消后台数据传输任务', '传输速率过低，系统已取消后台任务', '传输进度更新超时，系统已取消后台任务',
  '系统已暂停后台数据传输任务', '传输速率过低，系统已暂停后台任务', '系统负载过高，后台任务已暂停',
  '系统已恢复后台数据传输任务', '后台任务校验失败', '后台任务通知校验失败', '系统未找到 VPN 状态通知',
  '后台任务权限不足', 'VPN 状态通知已禁用', '系统报告用户移除了后台任务通知',
  '请先添加订阅', '配置库暂时不可用', '暂时无法读取当前配置', '节点测速暂未通过', '暂时无法读取连接设置'
];
const LIMIT = 16;
const RECOVERED = 25;
const TASK_CANCELLED = 26;
const TASK_LOW_SPEED = 27;
const TASK_STALE = 28;
const TASK_PAUSED = 29;
const TASK_PAUSED_LOW_SPEED = 30;
const TASK_PAUSED_HIGH_LOAD = 31;
const TASK_RESUMED = 32;
const TASK_INVALID = 33;
const NOTICE_INVALID = 34;
const NOTICE_MISSING = 35;
const TASK_DENIED = 36;
const NOTICE_DISABLED = 37;
const NOTICE_DISMISSED = 38;
const CHECKS_FAILED = 42;
const SYSTEM_BASE = 100;
// Append only. Keep in sync with vpnFaultKinds in native/go/journal.go.
// LowMemory and MemoryLimit are legacy buckets. They cannot identify an
// individual termination reason in records written before the split.
export enum VpnFault {
  Unknown, Signal, LowMemory, MemoryLimit, FdLimit, ThreadLimit, CpuLimit, Power,
  Temperature, Crash, Script, Freeze, Lifecycle, BackgroundTask, RemoteDied,
  MemoryWarning, FdWarning, ThreadWarning, OtherWarning,
  LowMemoryKill, SwapFull, OomKiller, PssLimit, PssSoftLimit, RssLimit, VmaLimit, JsHeapLimit
}

const SYSTEM: string[] = [
  '系统报告 VPN 扩展终止，原因未识别', 'VPN 扩展收到终止信号，触发原因未知',
  'VPN 扩展因系统内存压力被回收（旧记录）', 'VPN 扩展内存超限（旧记录）',
  'VPN 扩展文件描述符超限，已被系统终止', 'VPN 扩展线程超限，已被系统终止',
  'VPN 扩展后台 CPU 负载过高，已被系统终止', '省电模式清理了 VPN 扩展',
  '设备温度过高，VPN 扩展被终止', 'VPN 扩展原生进程崩溃', 'VPN 扩展脚本异常',
  '系统报告 VPN 扩展卡死', 'VPN 扩展生命周期超时', 'VPN 扩展后台任务被系统管控',
  'VPN 扩展依赖的系统服务已退出', 'VPN 扩展内存占用告警', 'VPN 扩展文件描述符告警',
  'VPN 扩展线程数告警', 'VPN 扩展资源占用告警',
  '整机内存不足，系统按优先级回收了 VPN 扩展', '交换空间接近耗尽，VPN 扩展被回收',
  '整机内存不足，内核终止了 VPN 扩展（OOM）', 'VPN 扩展 PSS 超限，已被系统终止',
  'VPN 扩展 PSS 超过后台检测阈值的两倍，已被系统终止', 'VPN 扩展 RSS 超限，已被系统终止',
  '系统报告 VPN 扩展虚拟内存区域异常（VMA）', '休眠时 VPN 扩展 JS 堆超限，已被系统终止'
];

interface Incident {
  at: number;
  code: number;
  pssKB?: number;
  rssKB?: number;
}

// APP_KILLED.last_exit_detail_info uses decimal strings in KB. Do not
// preserve raw event fields or treat an unavailable measurement as zero.
function memoryKB(value?: string | number): number | undefined {
  if (typeof value === 'string' && value.length <= 10 && /^[1-9][0-9]*$/.test(value)) {
    value = Number(value);
  }
  return typeof value === 'number' && Number.isInteger(value) && value > 0 && value <= 2147483647 ?
    value : undefined;
}

function event(item: Incident): SessionEvent {
  if (item.code === CHECKS_FAILED) {
    // Latency checks alone cannot tell whether the tunnel has failed.
    return { id: -item.at - 1, at: item.at, kind: 11, level: 3, source: 1, message: LABELS[item.code] };
  }
  const recovery = item.code === RECOVERED;
  const system = item.code >= SYSTEM_BASE;
  const task = item.code >= TASK_CANCELLED && item.code <= NOTICE_DISMISSED;
  const warning = item.code === 0 || (task && item.code !== TASK_RESUMED) ||
    (item.code >= SYSTEM_BASE + VpnFault.MemoryWarning &&
    item.code <= SYSTEM_BASE + VpnFault.OtherWarning);
  const kind = system ? item.code : (recovery ? 1 : (warning || task ? 0 : 7));
  let message = system ? SYSTEM[item.code - SYSTEM_BASE] : LABELS[item.code];
  if (system && !warning) {
    if (item.pssKB !== undefined) {
      message += ` · PSS ${item.pssKB} KB`;
    }
    if (item.rssKB !== undefined) {
      message += ` · RSS ${item.rssKB} KB`;
    }
  }
  return { id: -item.at - 1, at: item.at, kind: kind,
    level: recovery || item.code === TASK_RESUMED ? 2 : (warning ? 3 : 4), source: 1, message: message };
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
          ((row.code >= 0 && row.code < LABELS.length) ||
            (row.code >= SYSTEM_BASE && row.code < SYSTEM_BASE + SYSTEM.length))).map((row: Incident): Incident => {
          return { at: row.at, code: row.code, pssKB: memoryKB(row.pssKB), rssKB: memoryKB(row.rssKB) };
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

  checksFailed(): void {
    this.add(CHECKS_FAILED);
  }

  noticeLost(reason: number = 0): void {
    switch (reason) {
      case 2: this.add(TASK_CANCELLED); break;
      case 3: this.add(NOTICE_DISMISSED); break;
      case 4: this.add(TASK_LOW_SPEED); break;
      case 12: this.add(TASK_STALE); break;
      case 201: this.add(TASK_DENIED); break;
      case 9800005: this.add(TASK_INVALID); break;
      case 9800006: this.add(NOTICE_INVALID); break;
      case 1600007: this.add(NOTICE_MISSING); break;
      case 1600004:
      case 1600005:
      case 1600020: this.add(NOTICE_DISABLED); break;
      default: this.add(0);
    }
  }

  // Suspension and cancellation use different SDK enums. In particular,
  // 12 means load pressure here and a progress timeout in noticeLost().
  noticeSuspension(suspended: boolean, reason: number = 0): void {
    if (!suspended) {
      this.add(TASK_RESUMED);
    } else {
      this.add(reason === 4 ? TASK_PAUSED_LOW_SPEED : reason === 12 ? TASK_PAUSED_HIGH_LOAD : TASK_PAUSED);
    }
  }

  recovered(): void {
    this.add(RECOVERED);
  }

  systemFault(reason: VpnFault, timeMs: number, pss?: string | number, rss?: string | number): void {
    if (!Number.isInteger(reason) || reason < 0 || reason >= SYSTEM.length || !Number.isSafeInteger(timeMs) ||
      timeMs <= 0 || timeMs > Date.now() + 60000) {
      return;
    }
    const code = SYSTEM_BASE + reason;
    // Stable sub-millisecond offset for delayed, repeated and simultaneous reports.
    const at = timeMs * 1000 + code;
    if (!this.items.some((item: Incident) => item.at === at && item.code === code)) {
      this.add(code, at, memoryKB(pss), memoryKB(rss));
    }
  }

  clear(): void {
    this.items = [];
    try {
      fileIo.unlinkSync(this.path);
    } catch {
      // The journal's clear timestamp also suppresses older rows.
    }
  }

  private add(code: number, at: number = 0, pssKB?: number, rssKB?: number): void {
    let stamp = at || Math.max(Date.now() * 1000, (this.items[0]?.at ?? 0) + 1);
    while (this.items.some((other: Incident) => other.at === stamp)) {
      stamp++;
    }
    const item: Incident = { at: stamp, code: code, pssKB: pssKB, rssKB: rssKB };
    this.items = [item].concat(this.items).sort((a: Incident, b: Incident) => b.at - a.at).slice(0, LIMIT);
    if (!this.items.includes(item)) {
      return;
    }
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
