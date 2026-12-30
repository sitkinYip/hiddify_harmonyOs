import { AbilityConstant } from '@kit.AbilityKit';

export interface SessionEvent {
  id: number;
  at: number;
  message: string;
  source: number;
  level: number;
  kind: number;
  group?: number;
  reportKind?: number;
  reason?: number;
  age?: number;
  progressAge?: number;
  idle?: number;
}

export interface ExitRecord {
  previous: number;
  previousAt?: number; // Unix milliseconds, never the time the journal was opened.
  previousKind?: number;
}

export interface LogOptions extends ExitRecord {
  capacity: number;
  source: number;
  level: number;
  collect: number;
  until: number;
  since: number;
}

export interface NativeLog {
  at: number;
  level: number;
  source: number;
  message: string;
}

export interface LogPage {
  settings: LogOptions;
  rows?: NativeLog[];
  history?: NativeLog[];
  prompt?: boolean;
  version: string;
}

export interface LogReply {
  code: number;
  journal?: LogPage;
  archive?: string;
}

export const LEVELS: string[] = ['TRACE', 'DEBUG', 'INFO', 'WARN', 'ERROR', 'FATAL'];
export const SOURCES: string[] = ['全部来源', '应用', 'Core', 'sing-box', '启动'];
export const SIZES: number[] = [1000, 2500, 5000];
export const GROUPS: string[] = ['关键事件', '连接与退出', '网络与节点', '后台通知'];

export function defaultLogs(): LogOptions {
  return { capacity: 1000, source: 0, level: 0, collect: 2, until: 0, since: 0, previous: 0 };
}

// Persist only these numeric categories. Do not copy launch messages, process names or IDs.
const resourceLabels: string[] = ['', '系统内存不足', '应用内存超限', 'CPU 负载过高', '系统限制读写',
  '系统温控', '系统省电清理', '后台任务受限', '交换空间不足'];

function resourceKind(reason: string): number {
  switch (reason) {
    case 'Memory Pressure': case 'LowMemoryKill': case 'OomKiller': return 1;
    case 'App Memory Deterioration': case 'ResourceLeak(PSSLeak)': case 'ResourceLeak(PSSSoftLeak)':
    case 'RssThresholdKiller': case 'JsHeapSleepCleanKill': return 2;
    case 'CPU Highload': case 'CPU_EXT Highload': case 'CPUHighload': return 3;
    case 'IO Manage Control': return 4;
    case 'Temperature Control': case 'HighTemperature': return 5;
    case 'PowerSaveClean': return 6;
    case 'MaliciousContinuousTaskActive': case 'TransientTaskTimeout': return 7;
    case 'SwapFull': return 8;
    default: return 0;
  }
}

// LastExitDetailInfo.timestamp has no declared unit. Only accept plausible epoch values.
function exitMillis(value: number, before: number): number {
  if (!Number.isSafeInteger(value)) {
    return 0;
  }
  const ms = value < 1e11 ? value * 1000 : value >= 1e14 ? Math.floor(value / 1000) : value;
  return ms >= 946684800000 && ms <= before ? ms : 0;
}

export function mainExit(launch: AbilityConstant.LaunchParam, bundle: string): ExitRecord {
  const previous = launch.lastExitReason;
  const info = launch.lastExitDetailInfo;
  if (![1, 3, 4, 5, 6, 7, 10].includes(previous) || (info?.processName && info.processName !== bundle)) {
    return { previous: 0 };
  }
  const before = Math.min(launch.launchUTCTime || Date.now(), Date.now());
  const previousAt = exitMillis(info?.timestamp ?? 0, before);
  const previousKind = previous === 6 || previous === 7 ?
    resourceKind(info?.killReason ?? '') || resourceKind(launch.lastExitMessage) : 0;
  return { previous, previousAt, previousKind };
}

export function exitLabel(code: number, kind: number = 0): string {
  switch (code) {
    case 1:
    case 5: return '应用无响应';
    case 3: return '原生进程崩溃';
    case 4: return '脚本异常';
    case 6:
    case 7: return (Number.isInteger(kind) && resourceLabels[kind]) || (code === 6 ? '系统性能管控' : '系统资源管控');
    case 10: return '系统信号终止';
    case 11: return '退出时未完成清理';
    default: return '';
  }
}

export function exitTitle(code: number): string {
  return code === 11 ? 'VPN 扩展退出记录' : '主应用退出记录';
}

export function exitDetails(record: ExitRecord): string {
  const reason = exitLabel(record.previous, record.previousKind);
  if (!reason) {
    return '';
  }
  const at = record.previousAt ?? 0;
  if (record.previous === 11 || !Number.isSafeInteger(at) || at < 946684800000 || at > Date.now()) {
    return reason + ' · 退出时间未知';
  }
  const date = new Date(at);
  return date.getFullYear() + '-' + String(date.getMonth() + 1).padStart(2, '0') + '-' +
    String(date.getDate()).padStart(2, '0') + ' ' + date.toTimeString().slice(0, 8) + '\n' + reason;
}

// Only event codes, never a free-form message, may go into a diagnostic ZIP.
export function appKind(text: string): number {
  const hints: string[] = ['', 'HTTPS 验证通过', '网络', '正在启动', '正在应用', '断网保护', '正在关闭',
    'VPN 连接失败', '已断开', '自检', '选择', '测速', '更新', '重新检查', '已保存', '失败', '上次', '诊断', '导入'];
  for (let i = 1; i < hints.length; i++) {
    if (text.includes(hints[i])) {
      return i;
    }
  }
  return 0;
}

export function normalizeLog(row: NativeLog): SessionEvent {
  return { id: -row.at, at: row.at, level: row.level, source: row.source === 3 ? 3 : 2,
    message: row.message, kind: 0 };
}

export function eventDay(at: number): string {
  const date = new Date(Math.floor(at / 1000));
  return date.getFullYear() + '-' + String(date.getMonth() + 1).padStart(2, '0') + '-' +
    String(date.getDate()).padStart(2, '0');
}

export function eventTime(at: number): string {
  return eventDay(at) + ' ' + new Date(Math.floor(at / 1000)).toTimeString().slice(0, 8);
}

export function logLine(row: SessionEvent): string {
  return eventTime(row.at) + ' [' + LEVELS[row.level] + '] [' + SOURCES[row.source] + '] ' + row.message;
}

export function combinedLogs(local: SessionEvent[], native: SessionEvent[], settings: LogOptions,
  history: SessionEvent[] = []): SessionEvent[] {
  // Path checks and switches occur in both the current core log and its
  // independent daily files. Deduplicate only across those two sources.
  const seen = new Set<number>();
  history.forEach((row: SessionEvent): void => {
    if (row.source !== 1) {
      seen.add(row.at);
    }
  });
  const recent = local.concat(native.filter((row: SessionEvent) => !seen.has(row.at)))
    .filter((item: SessionEvent) => item.at > settings.since)
    .sort((a: SessionEvent, b: SessionEvent) => b.at - a.at || b.id - a.id).slice(0, settings.capacity);
  return recent.concat(history.filter((row: SessionEvent) => row.at > settings.since))
    .sort((a: SessionEvent, b: SessionEvent) => b.at - a.at || b.id - a.id);
}

export function filterLogs(items: SessionEvent[], settings: LogOptions, query: string, day: string = '',
  group: number = -1): SessionEvent[] {
  const term = query.trim().toLowerCase();
  return items.filter((v: SessionEvent): boolean => (group === -1 ? !settings.source || v.source === settings.source :
    (group === 0 ? !!v.group : v.group === group)) && (!day || eventDay(v.at) === day) &&
    v.level >= settings.level && (!term || logLine(v).toLowerCase().includes(term)));
}

interface ReportEntry {
  at: number;
  level: number;
  kind: number;
  reason?: number;
  age?: number;
  progressAge?: number;
  idle?: number;
}

export function appReport(events: SessionEvent[], incidents: SessionEvent[] = []): string {
  const entries = events.slice(0, 5000).concat(incidents).map((row: SessionEvent): ReportEntry => {
    return { at: row.at, level: row.level, kind: row.reportKind ?? row.kind, reason: row.reason,
      age: row.age, progressAge: row.progressAge, idle: row.idle };
  });
  return JSON.stringify(entries);
}
