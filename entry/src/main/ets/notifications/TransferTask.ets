import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { notificationManager } from '@kit.NotificationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const UPDATE_MS = 3000;
const NOTICE_MISSING = 1600007;

interface TransferRun {
  context: common.UIAbilityContext;
  onCancel: () => void;
  stopAgent?: WantAgent;
  homeAgent?: WantAgent;
  listener?: (info: backgroundTaskManager.ContinuousTaskCancelInfo) => void;
  ticket?: backgroundTaskManager.ContinuousTaskNotification;
  ready?: Promise<boolean>;
  pending?: Promise<boolean>;
  up: number;
  down: number;
  last?: number;
  templateOnly?: boolean;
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

// The UIAbility owns the continuous task. The system creates and removes the
// corresponding notification. Never create a replacement after it disappears.
export class TransferTask {
  private current?: TransferRun;
  private pendingStop?: backgroundTaskManager.ContinuousTaskNotification;
  private closing: Promise<void> = Promise.resolve();

  async start(context: common.UIAbilityContext, stopAgent: WantAgent | undefined,
    onCancel: () => void): Promise<boolean> {
    if (this.current?.ready) {
      return this.current.ready;
    }
    const run: TransferRun = { context: context, stopAgent: stopAgent, onCancel: onCancel, up: 0, down: 0 };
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
        run.onCancel();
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
      run.homeAgent = await wantAgent.getWantAgent({
        wants: [{ bundleName: run.context.applicationInfo.name, abilityName: 'EntryAbility' }],
        requestCode: 26220, actionType: wantAgent.OperationType.START_ABILITY,
        actionFlags: [wantAgent.WantAgentFlags.CONSTANT_FLAG]
      });
      if (this.current !== run) {
        return false;
      }
      // A dismissal can arrive before startBackgroundRunning resolves.
      const early: backgroundTaskManager.ContinuousTaskCancelInfo[] = [];
      const listener = (info: backgroundTaskManager.ContinuousTaskCancelInfo): void => {
        if (this.current !== run) {
          return;
        }
        if (!run.ticket) {
          early.push(info);
        } else if (run.ticket.continuousTaskId === undefined || info.id === run.ticket.continuousTaskId) {
          hilog.info(0, 'Hiddify', 'Transfer task cancelled code=%{public}d', info.detailedReason ?? info.reason);
          // The OS has already stopped this task. Never stop a subsequent task on its behalf.
          run.ticket = undefined;
          this.cancelled(run);
        }
      };
      backgroundTaskManager.on('continuousTaskCancel', listener);
      run.listener = listener;
      run.ticket = await backgroundTaskManager.startBackgroundRunning(run.context, ['dataTransfer'], run.homeAgent);
      for (const info of early) {
        listener(info);
      }
      if (this.current !== run || !Number.isInteger(run.ticket.notificationId)) {
        return false;
      }
      const ok = await this.update(run, run.up, run.down, 0, 0);
      if (ok && this.current === run) {
        hilog.info(0, 'Hiddify', 'Transfer task started');
        this.checkTask(run);
        return true;
      }
    } catch (err) {
      hilog.warn(0, 'Hiddify', 'Transfer task start failed code=%{public}d', (err as BusinessError).code ?? 0);
    }
    return false;
  }

  private async checkTask(run: TransferRun): Promise<void> {
    try {
      const tasks = await backgroundTaskManager.getAllContinuousTasks(run.context);
      if (this.current !== run || !run.ticket) {
        return;
      }
      const current = tasks.filter((item: backgroundTaskManager.ContinuousTaskInfo): boolean =>
        item.notificationId === run.ticket?.notificationId && item.backgroundModes.includes('dataTransfer'));
      hilog.info(0, 'Hiddify', 'Transfer tasks=%{public}d matching=%{public}d', tasks.length, current.length);
    } catch {
      hilog.info(0, 'Hiddify', 'Transfer task check unavailable');
    }
  }

  sample(up: number, down: number): void {
    const run = this.current;
    if (!run || !Number.isFinite(up) || !Number.isFinite(down) || up < 0 || down < 0) {
      return;
    }
    const now = Date.now();
    if (run.last === undefined && up === 0 && down === 0) {
      run.last = now;
      return;
    }
    const elapsed = run.last === undefined ? 0 : now - run.last;
    if (run.last !== undefined && elapsed >= 0 && elapsed < UPDATE_MS) {
      return;
    }
    if (run.pending && run.last !== undefined) {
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
      if (!ok) {
        this.cancelled(run);
      }
    });
  }

  private async update(run: TransferRun, up: number, down: number, tx: number, rx: number): Promise<boolean> {
    if (this.current !== run || !run.ticket) {
      return false;
    }
    const title = 'VPN · ↑ ' + size(tx) + '/s   ↓ ' + size(rx) + '/s';
    const text = '已上传 ' + size(up) + '    已下载 ' + size(down);
    if (!run.templateOnly && run.ticket.continuousTaskId !== undefined && deviceInfo.apiAvailable('26.0.1')) {
      try {
        const caption = run.stopAgent ? '点按断开  ·  ↑ ' + size(up) + '   ↓ ' + size(down) : text;
        backgroundTaskManager.updateDataTransferProgress(run.context, {
          continuousTaskId: run.ticket.continuousTaskId,
          wantAgent: run.stopAgent ?? run.homeAgent,
          progressInfo: { title: title, fileName: caption }
        });
        return true;
      } catch (reason) {
        const code = (reason as BusinessError).code ?? 0;
        hilog.warn(0, 'Hiddify', 'Transfer progress failed code=%{public}d', code);
        if (code === 9800005 || code === NOTICE_MISSING) {
          this.cancelled(run);
          return false;
        }
        run.templateOnly = true;
      }
    }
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
      return true;
    } catch (err) {
      const code = (err as BusinessError).code ?? 0;
      hilog.warn(0, 'Hiddify', 'Transfer task update failed code=%{public}d', code);
      if (code === 401 && run.stopAgent && this.current === run) {
        // Some system templates reject action buttons. Keep the same task and ID.
        run.stopAgent = undefined;
        return this.update(run, up, down, tx, rx);
      }
      if (code === NOTICE_MISSING) {
        this.cancelled(run);
      }
      return false;
    }
  }

  private cancelled(run: TransferRun): void {
    if (this.current === run) {
      this.close();
      try {
        run.onCancel();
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
      const old = tasks.find((item: backgroundTaskManager.ContinuousTaskInfo): boolean =>
        item.notificationId === ticket.notificationId && item.backgroundModes.includes('dataTransfer') &&
        (ticket.continuousTaskId === undefined || item.continuousTaskId === ticket.continuousTaskId));
      if (old) {
        const stopped: Promise<void> = backgroundTaskManager.stopBackgroundRunning(context, old.continuousTaskId);
        await stopped;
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
          const stopped: Promise<void> = backgroundTaskManager.stopBackgroundRunning(run.context, taskId);
          await stopped;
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
