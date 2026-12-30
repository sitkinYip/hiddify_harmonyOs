import { fileIo } from '@kit.CoreFileKit';
import { ExitRecord, SessionEvent } from '../profiles/Journal';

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
  '请先添加订阅', '配置库暂时不可用', '暂时无法读取当前配置', '节点测速暂未通过', '暂时无法读取连接设置',
  '系统判定长时任务使用不合规，后台任务已暂停', '长时任务未获用户授权，后台任务已暂停',
  '隧道验证未通过，正在重试', '隧道连续验证失败', '隧道验证恢复正常', 'IPv4 暂时不可用', 'IPv6 暂时不可用',
  '底层网络已断开', '底层网络已恢复', '未确认隧道回包', '检测到物理网卡直接回包',
  '主应用无响应', '主应用原生进程崩溃', '主应用脚本异常', '主应用受系统性能管控', '主应用受系统资源管控',
  '主应用收到终止信号', '主应用因系统内存不足退出', '主应用内存超限', '主应用 CPU 负载过高',
  '主应用受系统读写管控', '主应用受系统温控', '主应用被省电策略清理', '主应用后台任务受限', '主应用因交换空间不足退出'
];
// Separate UTC day slots prevent a busy hour or a burst of notification
// callbacks from evicting the previous seven days of exit evidence.
const DAYS = 8;
const LANES = 3;
const DAY_US = 86400000000;
const PER_DAY = 256;
const LEGACY_LIMIT = 16;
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
const TASK_POLICY = 44;
const TASK_NOT_AUTHORIZED = 45;
const NETWORK_BASE = 46;
const NETWORK: string[] = ['retry', 'failed', 'recovered', 'ipv4', 'ipv6', 'offline', 'online', 'unconfirmed', 'bypass'];
const MAIN_BASE = 55;
const MAIN_REASONS: number[] = [1, 3, 4, 6, 7, 10];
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
  reason?: number;
  age?: number;
  progressAge?: number;
  idle?: number;
}

function lane(code: number): number {
  if (code === 0 || (code >= TASK_CANCELLED && code <= NOTICE_DISMISSED) ||
    code === TASK_POLICY || code === TASK_NOT_AUTHORIZED) {
    return 2;
  }
  return (code >= NETWORK_BASE && code < MAIN_BASE) || code === CHECKS_FAILED ||
    (code >= 6 && code <= 9) ? 1 : 0;
}

function day(at: number): number {
  return Math.floor(at / DAY_US);
}

function slot(row: Incident): number {
  return (day(row.at) % DAYS) * LANES + lane(row.code);
}

function duration(value?: number): number | undefined {
  return value !== undefined && Number.isSafeInteger(value) && value >= 0 && value <= 86400 * 365 ? value : undefined;
}

function normalize(row: Incident): Incident {
  const reason = row.reason ?? 0;
  return { at: row.at, code: row.code, pssKB: memoryKB(row.pssKB), rssKB: memoryKB(row.rssKB),
    reason: Number.isInteger(reason) && reason >= 1 && reason <= 21 ? reason : undefined,
    age: duration(row.age), progressAge: duration(row.progressAge), idle: duration(row.idle) };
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
  const recovery = item.code === RECOVERED || item.code === TASK_RESUMED ||
    item.code === NETWORK_BASE + 2 || item.code === NETWORK_BASE + 6;
  const system = item.code >= SYSTEM_BASE;
  const task = lane(item.code) === 2;
  const network = item.code >= NETWORK_BASE && item.code < MAIN_BASE;
  const warning = task || item.code === CHECKS_FAILED ||
    (network && item.code !== NETWORK_BASE + 1 && item.code !== NETWORK_BASE + 8) ||
    (item.code >= SYSTEM_BASE + VpnFault.MemoryWarning &&
    item.code <= SYSTEM_BASE + VpnFault.OtherWarning);
  const kind = system ? item.code : (item.code === CHECKS_FAILED ? 11 : (task ? 0 : (network ? 2 : (recovery ? 1 : 7))));
  let message = system ? SYSTEM[item.code - SYSTEM_BASE] : LABELS[item.code];
  if (system && !warning) {
    if (item.pssKB !== undefined) {
      message += ` · PSS ${item.pssKB} KB`;
    }
    if (item.rssKB !== undefined) {
      message += ` · RSS ${item.rssKB} KB`;
    }
  }
  if (item.reason !== undefined) {
    message += ' · 原因 ' + item.reason;
  }
  if (item.age !== undefined) {
    message += ' · 运行 ' + item.age + ' 秒';
  }
  if (item.progressAge !== undefined) {
    message += ' · 距进度更新 ' + item.progressAge + ' 秒';
  }
  if (item.idle !== undefined) {
    message += ' · 空闲 ' + item.idle + ' 秒';
  }
  return { id: -item.at - 1, at: item.at, kind: kind, group: lane(item.code) + 1,
    reportKind: system ? item.code : 200 + item.code,
    reason: item.reason, age: item.age, progressAge: item.progressAge, idle: item.idle,
    level: recovery ? 2 : (warning ? 3 : 4), source: 1, message: message };
}

export class VpnIncidents {
  private path: string = '';
  private buckets: Map<number, Incident[]> = new Map<number, Incident[]>();
  private last: number = 0;
  onRecord?: (row: SessionEvent) => void;

  get rows(): SessionEvent[] {
    const items: Incident[] = [];
    const earliest = day(Date.now() * 1000) - DAYS + 1;
    for (let key = 0; key < DAYS * LANES; key++) {
      this.load(key);
    }
    this.buckets.forEach((rows: Incident[], key: number): void => {
      if (key < 0 || (rows.length && day(rows[0].at) >= earliest)) {
        items.push(...rows);
      }
    });
    return items.sort((a: Incident, b: Incident): number => b.at - a.at).map(event);
  }

  private filename(key: number): string {
    return this.path + (key < 0 ? '' : '-' + key) + '.json';
  }

  open(dir: string): void {
    if (!dir || this.path) {
      return;
    }
    this.path = dir + '/hdy-vpn-incidents';
    // Slot -1 is the original 16-entry file, read-only until explicit clear.
    // Load old days only for a delayed report or when diagnostics are open.
    this.load(-1);
    const first = (day(Date.now() * 1000) % DAYS) * LANES;
    for (let i = 0; i < LANES; i++) {
      this.load(first + i);
    }
  }

  private load(key: number): void {
    if (!this.path || this.buckets.has(key)) {
      return;
    }
    this.buckets.set(key, []);
    try {
      const path = this.filename(key);
      if (!fileIo.accessSync(path)) {
        return;
      }
      const raw = fileIo.readTextSync(path);
      if (raw.length > 65536) {
        return;
      }
      const rows = JSON.parse(raw) as Incident[];
      if (!Array.isArray(rows) || rows.length > (key < 0 ? LEGACY_LIMIT : PER_DAY)) {
        return;
      }
      const now = Date.now() * 1000;
      const valid = rows.filter((row: Incident): boolean => !!row && Number.isSafeInteger(row.at) &&
        row.at > 0 && row.at <= now + 60000000 && Number.isInteger(row.code) &&
        ((row.code >= 0 && row.code < LABELS.length) ||
          (row.code >= SYSTEM_BASE && row.code < SYSTEM_BASE + SYSTEM.length)) &&
        (key < 0 || (slot(row) === key && day(row.at) > day(now) - DAYS))).map(normalize);
      if (valid.length) {
        this.buckets.set(key, valid);
        this.last = Math.max(this.last, valid[0].at);
      }
    } catch {
      // One unreadable file must not discard the other days and categories.
    }
  }

  network(reason: string): void {
    const index = NETWORK.indexOf(reason);
    if (index >= 0) {
      this.add(NETWORK_BASE + index);
    }
  }

  mainExit(record: ExitRecord): void {
    const index = MAIN_REASONS.indexOf(record.previous === 5 ? 1 : record.previous);
    const time = record.previousAt ?? 0;
    if (index < 0 || !Number.isSafeInteger(time) || time <= 0 || time > Date.now()) {
      return;
    }
    const detail = record.previousKind ?? 0;
    const code = MAIN_BASE + (index >= 3 && index <= 4 && Number.isInteger(detail) && detail >= 1 && detail <= 8 ?
      MAIN_REASONS.length + detail - 1 : index);
    this.add(code, time * 1000 + code);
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
  noticeSuspension(suspended: boolean, reason: number = 0, age?: number, progressAge?: number, idle?: number): void {
    if (!suspended) {
      this.add(TASK_RESUMED);
      return;
    }
    const code = reason === 4 ? TASK_PAUSED_LOW_SPEED : reason === 12 ? TASK_PAUSED_HIGH_LOAD :
      reason === 11 ? TASK_POLICY : reason === 19 ? TASK_NOT_AUTHORIZED : TASK_PAUSED;
    this.store({ at: 0, code: code, reason: code === TASK_PAUSED ? reason : undefined,
      age: age, progressAge: progressAge, idle: idle });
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
    this.add(code, timeMs * 1000 + code, memoryKB(pss), memoryKB(rss));
  }

  clear(): void {
    this.buckets.clear();
    this.last = 0;
    if (this.path) {
      for (let key = -1; key < DAYS * LANES; key++) {
        const path = this.filename(key);
        this.remove(path);
        this.remove(path + '.tmp');
      }
    }
  }

  private remove(path: string): void {
    try {
      if (fileIo.accessSync(path)) {
        fileIo.unlinkSync(path);
      }
    } catch {
      // The journal's clear timestamp also suppresses older rows.
    }
  }

  private add(code: number, at: number = 0, pssKB?: number, rssKB?: number): void {
    this.store({ at: at, code: code, pssKB: pssKB, rssKB: rssKB });
  }

  private store(input: Incident): void {
    const item = normalize(input);
    const now = Date.now() * 1000;
    if (!item.at) {
      item.at = Math.max(now, this.last + 1);
    } else if (day(item.at) <= day(now) - DAYS) {
      return;
    }
    const key = slot(item);
    this.load(key);
    const rows = (this.buckets.get(key) ?? []).filter((row: Incident): boolean => day(row.at) === day(item.at));
    if (rows.some((row: Incident): boolean => row.at === item.at && row.code === item.code) ||
      this.buckets.get(-1)?.some((row: Incident): boolean => row.at === item.at && row.code === item.code)) {
      return;
    }
    this.last = Math.max(this.last, item.at);
    rows.push(item);
    rows.sort((a: Incident, b: Incident): number => b.at - a.at);
    if (rows.length > PER_DAY) {
      // Prefer dropping a duplicate category over the only report of a kill.
      const seen = new Set<number>();
      let victim = rows.length - 1;
      rows.forEach((row: Incident, i: number): void => {
        if (seen.has(row.code)) {
          victim = i;
        }
        seen.add(row.code);
      });
      rows.splice(victim, 1);
    }
    this.buckets.set(key, rows);
    if (this.path) {
      this.persist(key, rows);
    }
    this.onRecord?.(event(item));
  }

  private persist(key: number, rows: Incident[]): void {
    const path = this.filename(key);
    const temp = path + '.tmp';
    try {
      const raw = JSON.stringify(rows);
      const file = fileIo.openSync(temp, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
      try {
        if (fileIo.writeSync(file.fd, raw) !== raw.length) {
          throw new Error('incomplete');
        }
      } finally {
        fileIo.closeSync(file);
      }
      fileIo.renameSync(temp, path);
    } catch {
      this.remove(temp);
    }
  }
}
