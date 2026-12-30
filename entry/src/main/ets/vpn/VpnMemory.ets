import { AbilityConstant, appMemoryOptimizer, common, EnvironmentCallback } from '@kit.AbilityKit';
import { process, util } from '@kit.ArkTS';
import { systemDateTime } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { hidebug, hilog } from '@kit.PerformanceAnalysisKit';
import core from 'libhiddify.so';

export interface GoMemory {
  live?: number;
  objects?: number;
  free?: number;
  mapped?: number;
  gc?: number;
  routines?: number;
}

interface TrimReport {
  before: GoMemory;
  after: GoMemory;
}

interface Reply {
  code: number;
  memory?: TrimReport;
}

// Only runtime-wide counters, in KiB. Never forward them to the form, IPC or
// the exported journal. A normal sample piggybacks on the existing stats read.
function traceMemory(sample: GoMemory, level: number = 0, after: boolean = false): void {
  if (sample.mapped === undefined) {
    return;
  }
  hilog.info(0, 'HdyMemory', 'level=%{public}d after=%{public}d live=%{public}d objects=%{public}d ' +
    'free=%{public}d mapped=%{public}d gc=%{public}d routines=%{public}d', level, after ? 1 : 0,
    sample.live ?? 0, sample.objects ?? 0, sample.free ?? 0, sample.mapped, sample.gc ?? 0, sample.routines ?? 0);
}

// 1024 half-minute slots survive process restarts. Normal and pressure
// readings use separate records in each slot. No append, readback, or index
// update is needed, and an interrupted write affects only its own record.
const SLOTS = 1024;
const RECORD_BYTES = 256;
const NO_ADJ = -1001;

// Admit small keepalives only. Neither a foreground transition nor a long
// scheduler pause is evidence that a user connection has gone idle.
const QUIET_MS = 20000;
const MAX_GAP_MS = 5000;
const QUIET_BYTES = 8 * 1024;
const FILE_COOLDOWN_MS = 120000;

// procfs files can report size zero. Read a bounded prefix directly, without
// retaining the raw text or assuming that the sandbox exposes either file.
async function procValue(path: string): Promise<string> {
  try {
    const file = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
    try {
      const buffer = new ArrayBuffer(4096);
      const n = await fileIo.read(file.fd, buffer);
      return util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buffer, 0, n));
    } finally {
      await fileIo.close(file);
    }
  } catch {
    return '';
  }
}

function field(status: string, key: string): number {
  const match = new RegExp('^' + key + ':\\s+(\\d+)\\s+kB$', 'm').exec(status);
  return match ? Number(match[1]) : -1;
}

function counter(value?: number): number {
  return value !== undefined && Number.isSafeInteger(value) && value >= 0 ? value : -1;
}

function goFields(sample: GoMemory): number[] {
  // A normal stats object also contains traffic and node information. Only
  // copy this explicit allowlist, and do so before the first await.
  return [counter(sample.live), counter(sample.objects), counter(sample.free), counter(sample.mapped),
    counter(sample.gc), counter(sample.routines)];
}

async function processFields(): Promise<number[]> {
  const status = await procValue('/proc/self/status');
  const raw = (await procValue('/proc/self/oom_score_adj')).trim();
  const adj = /^-?\d{1,4}$/.test(raw) && Math.abs(Number(raw)) <= 1000 ? Number(raw) : NO_ADJ;
  let rss = field(status, 'VmRSS');
  let swap = field(status, 'VmSwap');
  let pss = -1;
  let vm = -1;
  let nativeKB = -1;
  let available = -1;
  try {
    const info = await hidebug.getAppNativeMemInfoAsync();
    // HiDebug includes SwapPss in pss, unlike a resident-only measurement.
    pss = counter(Number(info.pss));
    if (rss < 0) {
      rss = counter(Number(info.rss));
    }
  } catch {
    // The other fields are still useful without smaps_rollup.
  }
  try {
    vm = counter(Number(hidebug.getAppVMObjectUsedSize()));
    nativeKB = counter(Math.floor(Number(hidebug.getNativeHeapAllocatedSize()) / 1024));
    available = counter(Number(hidebug.getSystemMemInfo().availableMem));
  } catch {
    // Optional platform counters are never prerequisites for Go sampling.
  }
  return [rss, field(status, 'RssAnon'), field(status, 'RssFile'), swap, pss, adj, vm, nativeKB, available];
}

export class VpnMemory {
  private app?: common.ApplicationContext;
  private id: number = -1;
  private nextTrim: number = 0;
  private nextEviction: number = 0;
  private trimming: boolean = false;
  private idleDone: boolean = false;
  private idlePending: boolean = false;
  private quietSince: number = -1;
  private lastSample: number = -1;
  private lastUp: number = 0;
  private lastDown: number = 0;
  private lastAnswers: number = 0;
  private lastFailures: number = 0;
  private quietBytes: number = 0;
  private path: string = '';
  private writing: boolean[] = [false, false];

  start(app: common.ApplicationContext, dir: string): void {
    if (this.app) {
      return;
    }
    this.path = dir ? dir + '/hdy-vpn-memory-v1.bin' : '';
    this.idleDone = false;
    this.interruptIdle();
    const observer: EnvironmentCallback = {
      onConfigurationUpdated: () => {},
      onMemoryLevel: (level: AbilityConstant.MemoryLevel) => this.onLevel(level)
    };
    try {
      this.id = app.on('environment', observer);
      this.app = app;
    } catch {
      hilog.warn(0, 'HdyMemory', 'Memory observation unavailable');
    }
  }

  stop(): void {
    this.interruptIdle();
    const app = this.app;
    this.app = undefined;
    this.path = '';
    if (app && this.id >= 0) {
      try {
        app.off('environment', this.id).catch(() => {});
      } catch {
        hilog.warn(0, 'HdyMemory', 'Memory observer already removed');
      }
      this.id = -1;
    }
  }

  sample(sample: GoMemory): void {
    if (sample.mapped !== undefined) {
      traceMemory(sample);
      this.record(0, goFields(sample));
    }
  }

  interruptIdle(): void {
    this.quietSince = -1;
  }

  // Use the extension's existing verified, background traffic snapshots.
  // Budget a single file-page request per extension, even across reloads.
  // Reserve expensive Go collections and transport cleanup for OS pressure.
  background(up: number, down: number, answered: number, failures: number): void {
    if (this.idleDone || !this.path) {
      return;
    }
    if (this.trimming || counter(up) < 0 || counter(down) < 0 || counter(answered) < 0 || counter(failures) < 0) {
      this.interruptIdle();
      return;
    }
    const now = systemDateTime.getUptime(systemDateTime.TimeType.STARTUP);
    const delta = (up - this.lastUp) + (down - this.lastDown);
    if (this.quietSince < 0 || now <= this.lastSample || now - this.lastSample > MAX_GAP_MS ||
      up < this.lastUp || down < this.lastDown || answered !== this.lastAnswers || failures !== this.lastFailures ||
      this.quietBytes + delta > QUIET_BYTES) {
      this.quietSince = now;
      this.quietBytes = 0;
    } else {
      this.quietBytes += delta;
    }
    this.lastUp = up;
    this.lastDown = down;
    this.lastAnswers = answered;
    this.lastFailures = failures;
    this.lastSample = now;
    if (!this.idlePending && delta === 0 && now - this.quietSince >= QUIET_MS &&
      now >= this.nextEviction && now >= this.nextTrim) {
      this.idlePending = true;
      this.evict(true);
    } else if (this.idlePending && delta > 0) {
      this.interruptIdle();
    }
  }

  // Each ASCII slot contains a numeric JSON array, padded to RECORD_BYTES.
  // Wall ms, PID, level, uptime ms, Go fields, process fields, then optional
  // pre-trim Go fields. Missing values are -1 (-1001 for oom_score_adj).
  private async record(level: number, go: number[], before?: number[]): Promise<void> {
    const lane = level === 0 ? 0 : 1;
    const path = this.path;
    if (!path || this.writing[lane]) {
      return;
    }
    this.writing[lane] = true;
    try {
      const at = Date.now();
      const row = [at, process.pid, level, systemDateTime.getUptime(systemDateTime.TimeType.STARTUP)];
      const values = row.concat(go, await processFields(), before ?? []);
      const data = JSON.stringify(values);
      if (path !== this.path || data.length >= RECORD_BYTES || !values.every((v: number) => Number.isSafeInteger(v))) {
        return;
      }
      const slot = Math.floor(at / 30000) % SLOTS;
      const offset = (slot * 2 + lane) * RECORD_BYTES;
      const file = await fileIo.open(path, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE);
      try {
        await fileIo.write(file.fd, data.padEnd(RECORD_BYTES - 1) + '\n', { offset: offset });
      } finally {
        await fileIo.close(file);
      }
    } catch {
      // An unavailable diagnostics file must never affect the tunnel.
    } finally {
      this.writing[lane] = false;
    }
  }

  private onLevel(level: AbilityConstant.MemoryLevel): void {
    const critical = level === AbilityConstant.MemoryLevel.MEMORY_LEVEL_CRITICAL ||
      level === AbilityConstant.MemoryLevel.MEMORY_LEVEL_BACKGROUND_CRITICAL;
    // UI_HIDDEN is a visibility transition. Do not force GC on every Home.
    if (!this.app || (!critical && level !== AbilityConstant.MemoryLevel.MEMORY_LEVEL_LOW &&
      level !== AbilityConstant.MemoryLevel.MEMORY_LEVEL_BACKGROUND_LOW)) {
      return;
    }
    const now = systemDateTime.getUptime(systemDateTime.TimeType.STARTUP);
    if (critical && now >= this.nextEviction) {
      this.evict(false);
    }
    if (this.trimming || now < this.nextTrim) {
      return;
    }
    this.nextTrim = now + 30000;
    this.trim(critical ? 2 : 1);
  }

  private async trim(level: number): Promise<void> {
    this.trimming = true;
    try {
      const task: Promise<string> = core.command(JSON.stringify({ op: 'memoryPressure', index: level }));
      const result = JSON.parse(await task) as Reply;
      if (result.code === 0 && result.memory) {
        traceMemory(result.memory.before, level);
        traceMemory(result.memory.after, level, true);
        this.record(level, goFields(result.memory.after), goFields(result.memory.before));
      } else {
        this.nextTrim = 0;
      }
    } catch {
      hilog.warn(0, 'HdyMemory', 'Memory trim unavailable');
    } finally {
      this.trimming = false;
    }
  }

  private async evict(idle: boolean): Promise<void> {
    try {
      const start = this.quietSince;
      const before = idle ? field(await procValue('/proc/self/status'), 'RssFile') : -1;
      const now = systemDateTime.getUptime(systemDateTime.TimeType.STARTUP);
      // Foregrounding, stopping, a network change or a pressure callback can
      // overtake the asynchronous counter read. Never act on that stale window.
      if (idle && (this.idleDone || start !== this.quietSince || start < 0 || now - this.lastSample > MAX_GAP_MS ||
        now < this.nextEviction || now < this.nextTrim || this.trimming)) {
        return;
      }
      this.idleDone = true;
      this.nextEviction = now + FILE_COOLDOWN_MS;
      // The OS decides which clean code pages can be discarded. Do not
      // unload the shared library or touch the active tunnel descriptor.
      await appMemoryOptimizer.evictFilePages(['libhdygo.so']);
      if (idle) {
        const after = field(await procValue('/proc/self/status'), 'RssFile');
        hilog.info(0, 'HdyMemory', 'Idle file reclamation requested beforeKB=%{public}d afterKB=%{public}d',
          before, after);
      } else {
        hilog.info(0, 'HdyMemory', 'File reclamation requested');
      }
    } catch {
      hilog.warn(0, 'HdyMemory', 'File reclamation unavailable');
    } finally {
      if (idle) {
        this.idlePending = false;
      }
    }
  }
}
