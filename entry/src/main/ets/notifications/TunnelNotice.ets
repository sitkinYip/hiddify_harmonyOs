import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { BusinessError, commonEventManager } from '@kit.BasicServicesKit';
import { notificationManager } from '@kit.NotificationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { listen, unlisten } from '../vpn/VpnChannel';
import { noticeTitle, NoticeStyle, TransferTask } from './TransferTask';

const ID = 26213;

export async function requestNotice(context: common.UIAbilityContext): Promise<boolean> {
  try {
    if (!await notificationManager.isNotificationEnabled()) {
      await notificationManager.requestEnableNotification(context);
    }
    return await notificationManager.isNotificationEnabled();
  } catch {
    return false;
  }
}

function size(bytes: number): string {
  if (bytes < 1024) {
    return bytes + ' B';
  }
  if (bytes < 1048576) {
    return (bytes / 1024).toFixed(1) + ' KB';
  }
  return (bytes / 1048576).toFixed(1) + ' MB';
}

export class TunnelNotice {
  onRemoved?: (reason: number) => void;
  set onSuspension(callback: (suspended: boolean, reason: number, age?: number, progressAge?: number,
    idle?: number) => void) {
    this.transfer.onSuspension = callback;
  }

  set style(value: NoticeStyle) {
    this.transfer.style = value;
  }

  private bundle: string = '';
  private published: boolean = false;
  private next: number = 0;
  private pending?: Promise<void>;
  private closing?: Promise<void>;
  private last: number = 0;
  private uploaded: number = 0;
  private downloaded: number = 0;
  private proxy: boolean = false;
  private session: string = '';
  private hiddenSession: string = '';
  private event: string = '';
  private subscriber?: commonEventManager.CommonEventSubscriber;
  private stopSubscriber?: commonEventManager.CommonEventSubscriber;
  private onStop?: () => void;
  private hold: boolean = false;
  private removalAgent?: WantAgent;
  private stopAgent?: WantAgent;
  private readonly transfer: TransferTask = new TransferTask();
  private owner?: common.UIAbilityContext;
  private taskActive: boolean = false;

  foreground(): void {
    this.transfer.foreground();
  }

  enable(bundle: string, enabled: boolean, proxy: boolean = false, session: string = '',
    owner?: common.UIAbilityContext, onStop?: () => void, hold: boolean = false): Promise<void> {
    this.onStop = onStop;
    this.hold = hold;
    this.owner = proxy ? undefined : owner;
    if (!enabled || this.hiddenSession !== session) {
      this.hiddenSession = '';
    }
    const deferred = !!this.owner && this.transfer.awaitingForeground;
    this.bundle = enabled && !deferred && session && session !== this.hiddenSession ? bundle : '';
    this.proxy = proxy;
    this.session = session;
    this.last = 0;
    this.next = 0;
    this.sample(0, 0);
    return this.pending ?? Promise.resolve();
  }

  private removed(event: string, reason: number = 0, diagnostic: number = 0): void {
    if (this.event !== event || !this.bundle || !this.session) {
      return;
    }
    // A system cancellation blocks automatic retries until the next
    // foreground visit. A dismissal stays hidden for this whole session.
    if (reason === 0) {
      this.hiddenSession = this.session;
    }
    hilog.info(0, 'Hiddify', 'Notice hidden');
    // Diagnostic detail is never an instruction to repost a notification.
    this.onRemoved?.(diagnostic || reason);
    this.close();
  }

  private async createActions(session: string): Promise<void> {
    const bundle = this.bundle;
    const event = 'hdy.NOTICE.' + util.generateRandomUUID();
    this.event = event;
    this.subscriber = await listen(bundle, event, (): void => this.removed(event));
    try {
      this.removalAgent = await wantAgent.getWantAgent({
        wants: [{ bundleName: bundle, action: event }],
        requestCode: ID + 2, actionType: wantAgent.OperationType.SEND_COMMON_EVENT,
        actionFlags: [wantAgent.WantAgentFlags.CONSTANT_FLAG]
      });
      const stopEvent = 'hdy.stop.' + util.generateRandomUUID();
      if (this.onStop) {
        this.stopSubscriber = await listen(bundle, stopEvent, (): void => {
          if (session === this.session && event === this.event && !this.hold) {
            this.onStop?.();
          }
        });
        this.stopAgent = await wantAgent.getWantAgent({
          wants: [{ bundleName: bundle, action: stopEvent }],
          requestCode: ID + 1, actionType: wantAgent.OperationType.SEND_COMMON_EVENT,
          actionFlags: [wantAgent.WantAgentFlags.CONSTANT_FLAG]
        });
      } else {
        this.stopAgent = await wantAgent.getWantAgent({
          wants: [{ bundleName: bundle, abilityName: 'EntryAbility', action: stopEvent,
            parameters: { hdyNoticeStop: session } }],
          requestCode: ID + 1, actionType: wantAgent.OperationType.START_ABILITY,
          actionFlags: [wantAgent.WantAgentFlags.CONSTANT_FLAG]
        });
      }
    } catch {
      unlisten(this.stopSubscriber);
      this.stopSubscriber = undefined;
      unlisten(this.subscriber);
      this.subscriber = undefined;
      throw new Error('状态通知操作不可用');
    }
  }

  sample(up: number, down: number): void {
    if (this.taskActive) {
      this.transfer.sample(up, down);
      return;
    }
    if (!this.bundle || this.pending || Date.now() < this.next) {
      return;
    }
    const now = Date.now();
    const seconds = this.last > 0 ? Math.max(1, (now - this.last) / 1000) : 1;
    const tx = Math.floor(Math.max(0, up - this.uploaded) / seconds);
    const rx = Math.floor(Math.max(0, down - this.downloaded) / seconds);
    this.last = now;
    this.uploaded = up;
    this.downloaded = down;
    this.next = now + 3000;
    this.pending = this.publish(up, down, tx, rx);
  }

  private async publish(up: number, down: number, tx: number, rx: number): Promise<void> {
    try {
      const session = this.session;
      if (!this.stopAgent) {
        await this.createActions(session);
      }
      if (!this.bundle || !session || this.session !== session) {
        return;
      }
      if (this.owner) {
        const owner = this.owner;
        this.owner = undefined;
        const event = this.event;
        const started = await this.transfer.start(owner, this.hold ? undefined : this.stopAgent,
          (reason: number, diagnostic: number): void => this.removed(event, reason, diagnostic));
        if (!this.bundle || this.session !== session) {
          return;
        }
        if (started) {
          this.taskActive = true;
          this.transfer.sample(up, down);
          return;
        }
        // A rejected task has already been released. Only this failure path
        // may use the regular notice, never a user dismissal.
        hilog.warn(0, 'Hiddify', 'Transfer unavailable, using status notice');
      }
      const agent = await wantAgent.getWantAgent({
        wants: [{ bundleName: this.bundle, abilityName: 'EntryAbility' }],
        requestCode: ID,
        actionType: wantAgent.OperationType.START_ABILITY,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      });
      if (!this.bundle || !session) {
        return;
      }
      if (this.bundle && this.session === session && this.stopAgent && this.removalAgent) {
        await notificationManager.publish({
          id: ID, notificationSlotType: notificationManager.SlotType.SERVICE_INFORMATION,
          // Ask the system to preserve this service during a bulk clear. On
          // builds that ignore the hint, never recreate a dismissed notice.
          isOngoing: true, isUnremovable: true, isAlertOnce: true, tapDismissed: false,
          updateOnly: this.published, wantAgent: agent,
          removalWantAgent: this.removalAgent,
          actionButtons: this.hold ? undefined : [{ title: '断开连接', wantAgent: this.stopAgent }],
          content: {
            notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
            normal: { title: noticeTitle(this.proxy ? '本地代理' : 'VPN', tx, rx, this.transfer.style),
              text: this.transfer.style?.names || ('已上传 ' + size(up) + '    已下载 ' + size(down)) }
          }
        });
        if (!this.published) {
          this.published = true;
          await this.checkRetention();
        }
      }
    } catch (err) {
      const code = (err as BusinessError).code;
      hilog.warn(0, 'Hiddify', 'Notice publish failed code=%{public}d', code ?? 0);
      if ((code === 1600007 && this.published) || [1600004, 1600005, 1600020].includes(code)) {
        this.removed(this.event, 0, code);
      } else if (!this.stopAgent || [401, 1600014].includes(code)) {
        this.bundle = '';
      } else {
        this.next = Date.now() + 10000;
      }
    } finally {
      this.pending = undefined;
    }
  }

  private async checkRetention(): Promise<void> {
    try {
      const current = (await notificationManager.getActiveNotifications()).find(
        (item: notificationManager.NotificationRequest): boolean => item.id === ID);
      if (current) {
        hilog.info(0, 'Hiddify', 'Notice published ongoing=%{public}d unremovable=%{public}d',
          current.isOngoing ? 1 : 0, current.isUnremovable ? 1 : 0);
      }
    } catch {
      // Reading back the system's flags is optional.
    }
  }

  close(): Promise<void> {
    // A user dismissal and VPN teardown can arrive together. Both callers
    // must wait for the same cleanup before the next session reuses ID.
    if (!this.closing) {
      this.closing = this.release().finally((): void => {
        this.closing = undefined;
      });
    }
    return this.closing;
  }

  private async release(): Promise<void> {
    this.onStop = undefined;
    this.owner = undefined;
    this.taskActive = false;
    this.bundle = '';
    this.session = '';
    this.event = '';
    await Promise.all([this.transfer.close(), this.pending ?? Promise.resolve()]);
    unlisten(this.stopSubscriber);
    this.stopSubscriber = undefined;
    unlisten(this.subscriber);
    this.subscriber = undefined;
    const agents = [this.stopAgent, this.removalAgent];
    this.stopAgent = undefined;
    this.removalAgent = undefined;
    for (const agent of agents) {
      if (!agent) {
        continue;
      }
      try {
        await wantAgent.cancel(agent);
      } catch {
        // The system can revoke an expired action first.
      }
    }
    if (this.published) {
      this.published = false;
      try {
        await notificationManager.cancel(ID);
      } catch {
        // The user may already have dismissed this notification.
      }
    }
    this.next = 0;
  }
}
