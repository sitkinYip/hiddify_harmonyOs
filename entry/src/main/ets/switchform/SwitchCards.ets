import { common } from '@kit.AbilityKit';
import { formBindingData, formInfo, formProvider } from '@kit.FormKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { readTicket } from './SystemActions';

export interface CardStatus {
  state: string;
  node: string;
  up: string;
  down: string;
  proxy: boolean;
}

export function cardRate(value: number): string {
  const bytes = Math.max(0, Math.floor(value));
  if (bytes < 1024) {
    return bytes + ' B/s';
  }
  if (bytes < 1048576) {
    return (bytes / 1024).toFixed(1) + ' KB/s';
  }
  return (bytes / 1048576).toFixed(1) + ' MB/s';
}

export function cardLabel(value: string): string {
  // A malformed node label must not copy an import link or credentials to the launcher.
  if (/(:\/\/|[?&](?:token|key|auth|password)=|[\w.-]+:[^\s]+@)/i.test(value)) {
    return '';
  }
  return value.replace(/[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]/g, ' ').trim().slice(0, 128);
}

export class SwitchCards {
  private latest?: CardStatus;
  private sending: boolean = false;
  private lastCount: number = -1;
  private cacheUntil: number = 0;
  private forms: formInfo.RunningFormInfo[] = [];

  update(context: common.Context, value: CardStatus, force: boolean = false): void {
    if (force) {
      this.cacheUntil = 0;
    }
    this.latest = value;
    if (!this.sending) {
      this.flush(context);
    }
  }

  private async flush(context: common.Context): Promise<void> {
    this.sending = true;
    try {
      while (this.latest) {
        const status = this.latest;
        this.latest = undefined;
        if (Date.now() >= this.cacheUntil) {
          this.forms = (await formProvider.getPublishedRunningFormInfos()).filter(
            (item: formInfo.RunningFormInfo): boolean => item.formName === 'HiddifySwitch');
          this.cacheUntil = this.latest ? 0 : Date.now() + 12000;
        }
        let count = 0;
        for (const form of this.forms) {
          if (this.latest) {
            break;
          }
          const id = form.formId;
          const ticket = readTicket(context, id);
          if (!ticket) {
            continue;
          }
          try {
            await formProvider.updateForm(id, formBindingData.createFormBindingData({
              instance: id, ticket: ticket, formDimension: form.dimension, state: status.state,
              node: status.node, up: status.up, down: status.down, proxy: status.proxy
            }));
            count++;
          } catch (reason) {
            this.cacheUntil = 0;
            hilog.warn(0, 'Hiddify', 'Card update failed code=%{public}d', (reason as BusinessError).code ?? 0);
          }
        }
        if (this.lastCount !== count && !this.latest) {
          this.lastCount = count;
          hilog.info(0, 'Hiddify', 'Card targets=%{public}d', count);
        }
      }
    } catch (reason) {
      hilog.warn(0, 'Hiddify', 'Card lookup failed code=%{public}d', (reason as BusinessError).code ?? 0);
    } finally {
      this.sending = false;
      if (this.latest) {
        this.flush(context);
      }
    }
  }
}
