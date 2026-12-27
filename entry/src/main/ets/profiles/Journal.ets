export interface SessionEvent {
  id: number;
  at: number;
  message: string;
  source: number;
  level: number;
  kind: number;
}

export interface LogOptions {
  capacity: number;
  source: number;
  level: number;
  collect: number;
  until: number;
  since: number;
  previous: number;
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

export function defaultLogs(): LogOptions {
  return { capacity: 1000, source: 0, level: 0, collect: 2, until: 0, since: 0, previous: 0 };
}

export function exitLabel(code: number): string {
  switch (code) {
    case 1:
    case 5: return '上次运行时应用没有响应';
    case 3: return '上次运行时原生进程崩溃';
    case 4: return '上次运行时发生脚本异常';
    case 6:
    case 7: return '系统因资源限制关闭了应用';
    case 10: return '上次运行被系统信号终止';
    case 11: return '上次 VPN 进程退出时未完成清理';
    default: return '';
  }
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

const eventDate: Date = new Date();
export function eventTime(at: number): string {
  eventDate.setTime(Math.floor(at / 1000));
  return eventDate.toTimeString().slice(0, 8);
}

export function logLine(row: SessionEvent): string {
  return eventTime(row.at) + ' [' + LEVELS[row.level] + '] [' + SOURCES[row.source] + '] ' + row.message;
}

export function combinedLogs(local: SessionEvent[], native: SessionEvent[], settings: LogOptions): SessionEvent[] {
  return local.concat(native).filter((item: SessionEvent) => item.at > settings.since)
    .sort((a: SessionEvent, b: SessionEvent) => b.at - a.at || b.id - a.id).slice(0, settings.capacity);
}

export function filterLogs(items: SessionEvent[], settings: LogOptions, query: string): SessionEvent[] {
  const term = query.trim().toLowerCase();
  return items.filter((v: SessionEvent): boolean => (!settings.source || v.source === settings.source) &&
    v.level >= settings.level && (!term || logLine(v).toLowerCase().includes(term)));
}

export function appReport(events: SessionEvent[]): string {
  return JSON.stringify(events.slice(0, 5000), ['at', 'level', 'kind']);
}
