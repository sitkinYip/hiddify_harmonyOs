import { AbilityConstant, appMemoryOptimizer, common, EnvironmentCallback } from '@kit.AbilityKit';
import { systemDateTime } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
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
export function traceMemory(sample: GoMemory, level: number = 0, after: boolean = false): void {
  if (sample.mapped === undefined) {
    return;
  }
  hilog.info(0, 'HdyMemory', 'level=%{public}d after=%{public}d live=%{public}d objects=%{public}d ' +
    'free=%{public}d mapped=%{public}d gc=%{public}d routines=%{public}d', level, after ? 1 : 0,
    sample.live ?? 0, sample.objects ?? 0, sample.free ?? 0, sample.mapped, sample.gc ?? 0, sample.routines ?? 0);
}

export class VpnMemory {
  private app?: common.ApplicationContext;
  private id: number = -1;
  private nextTrim: number = 0;
  private nextEviction: number = 0;
  private trimming: boolean = false;

  start(app: common.ApplicationContext): void {
    if (this.app) {
      return;
    }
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
    const app = this.app;
    this.app = undefined;
    if (app && this.id >= 0) {
      try {
        app.off('environment', this.id).catch(() => {});
      } catch {
        hilog.warn(0, 'HdyMemory', 'Memory observer already removed');
      }
      this.id = -1;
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
      this.nextEviction = now + 120000;
      this.evict();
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
      } else {
        this.nextTrim = 0;
      }
    } catch {
      hilog.warn(0, 'HdyMemory', 'Memory trim unavailable');
    } finally {
      this.trimming = false;
    }
  }

  private async evict(): Promise<void> {
    try {
      // The OS decides which clean code pages can be discarded. Do not
      // unload the shared library or touch the active tunnel descriptor.
      await appMemoryOptimizer.evictFilePages(['libhdygo.so']);
      hilog.info(0, 'HdyMemory', 'File reclamation requested');
    } catch {
      hilog.warn(0, 'HdyMemory', 'File reclamation unavailable');
    }
  }
}
