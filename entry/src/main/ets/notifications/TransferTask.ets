import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { notificationManager } from '@kit.NotificationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

// Indexed by consecutive service failures. Wait for a fresh traffic sample
// even after the delay expires, without creating a timer or another task.
const UPDATE_DELAYS_MS: number[] = [3000, 3000, 3000, 6000, 12000, 24000, 30000];
const NOTICE_MISSING = 1600007;
// Bound idle live-view IPC. Use real samples only and keep the reporting
// interval well below the system's ten-minute progress timeout.
const IDLE_REPORT_MS = 60000;

function secondsSince(now: number, at?: number): number {
  return at === undefined || at > now ? -1 : Math.floor((now - at) / 1000);
}

// startContinuousTask returns the task ID only. On 26.0.0 the template
// instead needs the notification ID and the task ID may be absent.
interface TransferTicket {
  continuousTaskId?: number;
  notificationId?: number;
}

function matchesTask(item: backgroundTaskManager.ContinuousTaskInfo, ticket: TransferTicket): boolean {
  return item.backgroundModes.includes('dataTransfer') &&
    (ticket.continuousTaskId === undefined || item.continuousTaskId === ticket.continuousTaskId) &&
    (ticket.notificationId === undefined || item.notificationId === ticket.notificationId) &&
    (ticket.continuousTaskId !== undefined || ticket.notificationId !== undefined);
}

interface TransferRun {
  context: common.UIAbilityContext;
  onCancel: (reason: number, diagnostic: number) => void;
  stopAgent?: WantAgent;
  homeAgent?: WantAgent;
  listener?: (info: backgroundTaskManager.ContinuousTaskCancelInfo) => void;
  suspend?: (info: backgroundTaskManager.ContinuousTaskSuspendInfo) => void;
  active?: (info: backgroundTaskManager.ContinuousTaskActiveInfo) => void;
  suspended?: boolean;
  ticket?: TransferTicket;
  ready?: Promise<boolean>;
  pending?: Promise<boolean>;
  up: number;
  down: number;
  started: number;
  previousUp?: number;
  previousDown?: number;
  activity?: number;
  reported?: number;
  idleView?: NoticeStyle;
  last?: number;
  // Undefined until the first successful update. Startup still requires
  // confirmation that the system can display our progress.
  updateFailures?: number;
  releaseFailed?: boolean;
}

function size(bytes: number): string {
  if (bytes < 1024) {
    return bytes + ' B';
  }
  if (bytes < 1048576) {
    return (bytes / 1024).toFixed(1) + ' KB';
  }
  if (bytes < 1073741824) {
    return (bytes / 1048576).toFixed(1) + ' MB';
  }
  return (bytes / 1073741824).toFixed(2) + ' GB';
}

export interface NoticeStyle {
  speed: boolean;
  names: string;
}

export function noticeTitle(mode: string, tx: number, rx: number, style?: NoticeStyle): string {
  return style?.speed === false ? mode : mode + ' · ↑ ' + size(tx) + '/s   ↓ ' + size(rx) + '/s';
}

// The UIAbility owns the continuous task. The system creates and removes the
// corresponding notification. A swipe must never create a replacement.
export class TransferTask {
  style?: NoticeStyle;
  onSuspension?: (suspended: boolean, reason: number, age?: number, progressAge?: number, idle?: number) => void;
  // A recovered extension can have a new session ID while the owner has
  // stayed in the background. That must not override an OS suspension.
  private deferred: boolean = false;
  private current?: TransferRun;
  private pendingStop?: TransferTicket;
  private closing: Promise<void> = Promise.resolve();

  get awaitingForeground(): boolean {
    return this.deferred;
  }

  foreground(): void {
    this.deferred = false;
  }

  async start(context: common.UIAbilityContext, stopAgent: WantAgent | undefined,
    onCancel: (reason: number, diagnostic: number) => void): Promise<boolean> {
    if (this.current?.ready) {
      return this.current.ready;
    }
    const run: TransferRun = { context: context, stopAgent: stopAgent, onCancel: onCancel,
      up: 0, down: 0, started: Date.now() };
    this.current = run;
    run.ready = this.initialize(run);
    return run.ready;
  }

  private async initialize(run: TransferRun): Promise<boolean> {
    run.pending = this.open(run, this.closing);
    const started = await run.pending;
    run.pending = undefined;
    if (!started && this.current === run) {
      await this.close();
      if (run.releaseFailed) {
        // A task which failed both its first update and stop can still own
        // the system notification. Do not publish a second one over it.
        run.onCancel(0, 0);
      }
    }
    return started && this.current === run;
  }

  private async open(run: TransferRun, previous: Promise<void>): Promise<boolean> {
    await previous;
    if (this.pendingStop && !await this.retryStop(run.context)) {
      run.releaseFailed = true;
      return false;
    }
    if (this.current !== run) {
      return false;
    }
    try {
      const managed = deviceInfo.apiAvailable('26.0.1');
      run.homeAgent = await wantAgent.getWantAgent({
        wants: [{ bundleName: run.context.applicationInfo.name, abilityName: 'EntryAbility' }],
        requestCode: 26220, actionType: wantAgent.OperationType.START_ABILITY,
        actionFlags: [wantAgent.WantAgentFlags.CONSTANT_FLAG]
      });
      if (this.current !== run) {
        return false;
      }
      // All three events can arrive before the start promise returns the ID.
      const early: Array<() => void> = [];
      const dispatch = (id: number, apply: () => void): void => {
        if (this.current !== run) {
          return;
        }
        if (!run.ticket) {
          early.push((): void => dispatch(id, apply));
        } else if (run.ticket.continuousTaskId === undefined || id === run.ticket.continuousTaskId) {
          apply();
        }
      };
      const listener = (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
        dispatch(info.id, (): void => {
          const detail = info.detailedReason ?? 0;
          hilog.warn(0, 'Hiddify', 'Transfer task cancelled reason=%{public}d detail=%{public}d', info.reason, detail);
          // A user dismissal (1/3) or ambiguous cancellation stays hidden.
          const system = info.reason === 2 && detail !== 3;
          this.deferred = system;
          // The OS has already stopped this task. Never stop a subsequent task on its behalf.
          run.ticket = undefined;
          const reason = system ? (detail === 4 || detail === 12 ? detail : 2) : 0;
          this.cancelled(run, reason, info.reason === 1 && detail === 3 ? 3 : reason);
        });
      };
      backgroundTaskManager.on('continuousTaskCancel', listener);
      run.listener = listener;
      // Register activation first so a partial registration cannot leave
      // an unresumable suspended task. No progress updates while suspended.
      const resume = (): void => {
        if (run.suspended) {
          run.suspended = false;
          this.deferred = false;
          run.last = undefined;
          run.previousUp = undefined;
          run.previousDown = undefined;
          run.activity = undefined;
          run.idleView = undefined;
          hilog.warn(0, 'Hiddify', 'Transfer task resumed');
          this.suspension(run, false);
        }
      };
      const activate = (info: backgroundTaskManager.ContinuousTaskActiveInfo): void => {
        dispatch(info.id, resume);
      };
      const suspend = (info: backgroundTaskManager.ContinuousTaskSuspendInfo): void => {
        dispatch(info.continuousTaskId, (): void => {
          if (info.suspendState === false) {
            resume();
          } else if (info.suspendState && !run.suspended) {
            run.suspended = true;
            this.deferred = true;
            const detail = info.suspendMessage?.reason;
            const code = detail !== undefined && Number.isInteger(detail) && detail > 0 && detail <= 21 ?
              detail : info.suspendReason;
            this.suspension(run, true, Number.isInteger(code) && code > 0 && code <= 21 ? code : 0);
          }
        });
      };
      try {
        backgroundTaskManager.on('continuousTaskActive', activate);
        run.active = activate;
        backgroundTaskManager.on('continuousTaskSuspend', suspend);
        run.suspend = suspend;
      } catch {
        hilog.warn(0, 'Hiddify', 'Transfer suspension callbacks unavailable');
      }
      run.started = Date.now();
      if (managed) {
        // A separate default notification can arrive after a short-lived
        // task has stopped. Supply the speed view in the start request.
        const request = new backgroundTaskManager.ContinuousTaskRequest();
        request.backgroundTaskModes = [backgroundTaskManager.BackgroundTaskMode.MODE_DATA_TRANSFER];
        request.backgroundTaskSubmodes = [backgroundTaskManager.BackgroundTaskSubmode.SUBMODE_LIVE_VIEW_NOTIFICATION];
        request.wantAgent = run.homeAgent;
        request.progressInfo = this.progress(0, 0, 0, 0);
        const id = await backgroundTaskManager.startContinuousTask(run.context, request);
        run.ticket = { continuousTaskId: id };
        run.reported = Date.now();
        run.updateFailures = 0;
      } else {
        const ticket = await backgroundTaskManager.startBackgroundRunning(run.context, ['dataTransfer'], run.homeAgent);
        run.ticket = { notificationId: ticket.notificationId, continuousTaskId: ticket.continuousTaskId };
      }
      for (const apply of early) {
        apply();
      }
      early.length = 0;
      if (this.current !== run || !run.ticket ||
        !Number.isInteger(managed ? run.ticket.continuousTaskId : run.ticket.notificationId)) {
        return false;
      }
      const ok = managed || run.suspended || await this.update(run, run.up, run.down, 0, 0);
      if (ok && this.current === run) {
        hilog.info(0, 'Hiddify', 'Transfer task started');
        this.checkTask(run);
        return true;
      }
    } catch (err) {
      const code = (err as BusinessError).code ?? 0;
      hilog.warn(0, 'Hiddify', 'Transfer task start failed code=%{public}d', code);
      if (code === 201 || code === 9800006) {
        this.cancelled(run, 0, code);
      }
    }
    return false;
  }

  private suspension(run: TransferRun, suspended: boolean, reason: number = 0): void {
    const now = Date.now();
    const age = secondsSince(now, run.started);
    const progress = secondsSince(now, run.reported);
    const idle = secondsSince(now, run.activity);
    if (suspended) {
      hilog.warn(0, 'Hiddify',
        'Transfer task suspended reason=%{public}d age=%{public}d progress=%{public}d idle=%{public}d',
        reason, age, progress, idle);
    }
    try {
      this.onSuspension?.(suspended, reason, age, progress, idle);
    } catch {
      // Recording an event must not change the task or its notification.
    }
  }

  private async checkTask(run: TransferRun): Promise<void> {
    try {
      const tasks = await backgroundTaskManager.getAllContinuousTasks(run.context);
      if (this.current !== run || !run.ticket) {
        return;
      }
      const ticket = run.ticket;
      const current = tasks.filter((item: backgroundTaskManager.ContinuousTaskInfo): boolean => matchesTask(item, ticket));
      hilog.info(0, 'Hiddify', 'Transfer tasks=%{public}d matching=%{public}d', tasks.length, current.length);
    } catch {
      hilog.info(0, 'Hiddify', 'Transfer task check unavailable');
    }
  }

  sample(up: number, down: number): void {
    const run = this.current;
    if (!run || run.suspended || !Number.isFinite(up) || !Number.isFinite(down) || up < 0 || down < 0) {
      return;
    }
    const now = Date.now();
    // Measure counter changes independently of (possibly throttled or
    // rejected) notification updates. A reset begins a new observation.
    if (run.previousUp !== up || run.previousDown !== down) {
      run.activity = now;
      run.previousUp = up;
      run.previousDown = down;
    }
    if (run.last === undefined && up === 0 && down === 0) {
      run.last = now;
      return;
    }
    const elapsed = run.last === undefined ? 0 : now - run.last;
    if (run.last !== undefined && elapsed >= 0 && elapsed < UPDATE_DELAYS_MS[run.updateFailures ?? 0]) {
      return;
    }
    if (run.pending && run.last !== undefined) {
      return;
    }
    if (run.idleView && run.idleView.names === (this.style?.names ?? '') &&
      run.idleView.speed === (this.style?.speed !== false) &&
      run.reported !== undefined && now >= run.reported && now - run.reported < IDLE_REPORT_MS &&
      run.updateFailures === 0 && up === run.up && down === run.down) {
      run.last = now;
      return;
    }
    const tx = elapsed > 0 ? Math.floor(Math.max(0, up - run.up) * 1000 / elapsed) : 0;
    const rx = elapsed > 0 ? Math.floor(Math.max(0, down - run.down) * 1000 / elapsed) : 0;
    run.up = up;
    run.down = down;
    run.last = now;
    if (run.pending) {
      return;
    }
    run.pending = this.update(run, up, down, tx, rx);
    run.pending.then((ok: boolean): void => {
      run.pending = undefined;
      if (!ok && !run.suspended) {
        this.cancelled(run);
      }
    });
  }

  // A transient failure leaves the existing live view intact. Only the next
  // throttled sample may try again, using fresh counters and the same ID.
  private retryNextSample(run: TransferRun): boolean {
    if (this.current !== run || run.updateFailures === undefined) {
      return false;
    }
    run.updateFailures = Math.min(run.updateFailures + 1, UPDATE_DELAYS_MS.length - 1);
    return true;
  }

  private progress(up: number, down: number, tx: number, rx: number): backgroundTaskManager.ProgressInfo {
    return {
      title: noticeTitle('VPN', tx, rx, this.style),
      fileName: this.style?.names || ('已上传 ' + size(up) + '    已下载 ' + size(down))
    };
  }

  private async update(run: TransferRun, up: number, down: number, tx: number, rx: number): Promise<boolean> {
    if (this.current !== run || !run.ticket) {
      return false;
    }
    // Capture what was submitted. A node or privacy setting may change
    // while the service is publishing the previous view.
    const idle: NoticeStyle | undefined = tx === 0 && rx === 0 ?
      { speed: this.style?.speed !== false, names: this.style?.names ?? '' } : undefined;
    // API 26.0.1 owns the live view. Publishing custom actions against its
    // notification ID is system-only (202), even when the ID is visible.
    if (run.ticket.notificationId === undefined) {
      if (run.ticket.continuousTaskId === undefined || !deviceInfo.apiAvailable('26.0.1')) {
        return false;
      }
      try {
        backgroundTaskManager.updateDataTransferProgress(run.context, {
          continuousTaskId: run.ticket.continuousTaskId,
          wantAgent: run.homeAgent,
          progressInfo: this.progress(up, down, tx, rx)
        });
        run.reported = Date.now();
        run.idleView = idle;
        run.updateFailures = 0;
        return true;
      } catch (reason) {
        const code = (reason as BusinessError).code ?? 0;
        hilog.warn(0, 'Hiddify', 'Transfer progress failed code=%{public}d', code);
        if (code === 201 || code === 9800005 || code === 9800006 || code === NOTICE_MISSING) {
          this.cancelled(run, 0, code);
          return false;
        }
        if (code === 9800004 || code === 9800007) {
          // A temporary service or storage failure does not invalidate
          // a previously working progress API.
          return this.retryNextSample(run);
        }
        return false;
      }
    }
    const title = noticeTitle('VPN', tx, rx, this.style);
    const text = this.style?.names || ('已上传 ' + size(up) + '    已下载 ' + size(down));
    // API 26.0.0 updates the system-owned type 8 live view by notification ID.
    // A VPN has no fixed transfer size, so the template has no percentage.
    const request: notificationManager.NotificationRequest = {
      id: run.ticket.notificationId, updateOnly: true, tapDismissed: false, isAlertOnce: true, isUnremovable: true,
      notificationSlotType: notificationManager.SlotType.LIVE_VIEW, wantAgent: run.homeAgent,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_SYSTEM_LIVE_VIEW,
        systemLiveView: { typeCode: 8, title: title, text: text }
      },
      template: { name: 'downloadTemplate', data: { title: title, fileName: text } }
    };
    if (run.stopAgent) {
      request.actionButtons = [{ title: '断开连接', wantAgent: run.stopAgent }];
    }
    try {
      await notificationManager.publish(request);
      run.reported = Date.now();
      run.idleView = idle;
      run.updateFailures = 0;
      return true;
    } catch (err) {
      const code = (err as BusinessError).code ?? 0;
      hilog.warn(0, 'Hiddify', 'Transfer task update failed code=%{public}d', code);
      // An in-flight legacy template update may lose its notification
      // while the OS is suspending the task. Wait for activation/cancel.
      if (run.suspended) {
        return true;
      }
      if (code === 401 && run.stopAgent && this.current === run) {
        // Some system templates reject action buttons. Keep the same task and ID.
        run.stopAgent = undefined;
        return this.update(run, up, down, tx, rx);
      }
      // A disabled notification or slot also forbids a regular notice on
      // startup. A device refusing only the live template can still fall back.
      if (code === NOTICE_MISSING || code === 1600004 || code === 1600005 || code === 1600020) {
        this.cancelled(run, 0, code);
        return false;
      }
      // Only retry service errors, throttling and resource shortages.
      // Permission revocation and disabled slots must take effect at once.
      if ([1600001, 1600002, 1600003, 1600009, 1600012, 2300007].includes(code)) {
        return this.retryNextSample(run);
      }
      return false;
    }
  }

  private cancelled(run: TransferRun, reason: number = 0, diagnostic: number = 0): void {
    if (this.current === run) {
      this.close();
      try {
        run.onCancel(reason, diagnostic);
      } catch {
        hilog.warn(0, 'Hiddify', 'Transfer task cancellation callback failed');
      }
    }
  }

  async close(): Promise<void> {
    const run = this.current;
    if (run) {
      this.current = undefined;
      this.closing = this.release(run);
    }
    await this.closing;
  }

  private async retryStop(context: common.UIAbilityContext): Promise<boolean> {
    const ticket = this.pendingStop;
    if (!ticket) {
      return true;
    }
    try {
      const tasks = await backgroundTaskManager.getAllContinuousTasks(context, true);
      const old = tasks.find((item: backgroundTaskManager.ContinuousTaskInfo): boolean => matchesTask(item, ticket));
      if (old) {
        await backgroundTaskManager.stopBackgroundRunning(context, old.continuousTaskId);
      }
      this.pendingStop = undefined;
      return true;
    } catch (reason) {
      hilog.warn(0, 'Hiddify', 'Transfer cleanup unconfirmed code=%{public}d', (reason as BusinessError).code ?? 0);
      return false;
    }
  }

  private async release(run: TransferRun): Promise<void> {
    await run.pending;
    if (run.suspend) {
      try {
        backgroundTaskManager.off('continuousTaskSuspend', run.suspend);
      } catch {
        hilog.warn(0, 'Hiddify', 'Transfer suspend unsubscribe failed');
      }
    }
    if (run.active) {
      try {
        backgroundTaskManager.off('continuousTaskActive', run.active);
      } catch {
        hilog.warn(0, 'Hiddify', 'Transfer activation unsubscribe failed');
      }
    }
    if (run.listener) {
      try {
        backgroundTaskManager.off('continuousTaskCancel', run.listener);
      } catch (err) {
        hilog.warn(0, 'Hiddify', 'Transfer task unsubscribe failed code=%{public}d', (err as BusinessError).code ?? 0);
      }
    }
    if (run.ticket) {
      try {
        if (run.ticket.continuousTaskId !== undefined) {
          const taskId: number = run.ticket.continuousTaskId;
          await backgroundTaskManager.stopBackgroundRunning(run.context, taskId);
        } else {
          // The single-task overload may omit the task ID on older systems.
          await backgroundTaskManager.stopBackgroundRunning(run.context);
        }
        hilog.info(0, 'Hiddify', 'Transfer task stopped');
      } catch (err) {
        this.pendingStop = run.ticket;
        run.releaseFailed = !await this.retryStop(run.context);
        hilog.info(0, 'Hiddify', 'Transfer task stop code=%{public}d', (err as BusinessError).code ?? 0);
      }
    }
    if (run.homeAgent) {
      try {
        await wantAgent.cancel(run.homeAgent);
      } catch {
        // The system may already have released the action. The caller owns stopAgent.
      }
    }
  }
}
