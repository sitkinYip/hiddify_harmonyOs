import { common, wantAgent } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';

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

// Only report totals. Never put a server, profile or connection URL on the lock screen.
export class TunnelNotice {
  private bundle: string = '';
  private published: boolean = false;
  private next: number = 0;
  private pending?: Promise<void>;

  enable(bundle: string, enabled: boolean): void {
    this.bundle = enabled ? bundle : '';
    this.sample(0, 0);
  }

  sample(up: number, down: number): void {
    if (!this.bundle || this.pending || Date.now() < this.next) {
      return;
    }
    this.next = Date.now() + 30000;
    this.pending = this.publish(up, down);
  }

  private async publish(up: number, down: number): Promise<void> {
    try {
      const agent = await wantAgent.getWantAgent({
        wants: [{ bundleName: this.bundle, abilityName: 'EntryAbility' }],
        requestCode: ID,
        operationType: wantAgent.OperationType.START_ABILITY,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      });
      if (this.bundle) {
        await notificationManager.publish({
          id: ID, notificationSlotType: notificationManager.SlotType.SERVICE_INFORMATION,
          isAlertOnce: true, tapDismissed: false, updateOnly: this.published, wantAgent: agent,
          autoDeletedTime: Date.now() + 90000,
          content: {
            notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
            normal: { title: 'Hiddify VPN 已连接', text: '↑ ' + size(up) + '    ↓ ' + size(down) }
          }
        });
        this.published = true;
      }
    } catch {
      // Respect dismissal or revoked permission. Neither affects the VPN lifecycle.
      this.bundle = '';
    } finally {
      this.pending = undefined;
    }
  }

  async close(): Promise<void> {
    this.bundle = '';
    await this.pending;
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
