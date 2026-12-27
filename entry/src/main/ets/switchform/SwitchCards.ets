import { common } from '@kit.AbilityKit';
import { formBindingData, formInfo, formProvider } from '@kit.FormKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { CARD_ACTIONS, CARD_OPTIONS, cardCaptions, readTicket } from './SystemActions';
import { AppSettings } from '../settings/SettingsStore';
import { AUTO_NODE, VpnProfile } from '../profiles/ProfileStore';
import { noQuotaLimit } from '../profiles/ProfileQuota';
import { cardEnglish, displayedButtons, readCardPreferences, savedCardLanguage, saveCardLanguage } from './CardPreferences';

export interface CardExtras {
  // Controller input only. Never forward node lists to a form.
  exit?: CardExit;
  noticeNames?: boolean;
  noticeSpeed?: boolean;
  profile: string;
  usage: string;
  ping: string;
  remote: boolean;
  feedback: string;
  enabled: string[];
}

export interface CardExit {
  version: number;
  names: string[];
  selected: string;
  active: string;
}

export interface CardStatus {
  state: string;
  node: string;
  up: string;
  down: string;
  proxy: boolean;
  extras?: CardExtras;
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

function usageSize(bytes: number): string {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  let size = Math.max(0, bytes || 0);
  let index = 0;
  while (size >= 1024 && index < units.length - 1) {
    size /= 1024;
    index++;
  }
  return size.toFixed(index ? 1 : 0) + ' ' + units[index];
}

// A cold card call has no page or window, so derive the same projection
// from the stored profile and preferences on both paths.
export function cardExtras(config: AppSettings, profile?: VpnProfile, exit?: VpnProfile,
  active: string = '', delay: number = 0, feedback: string = ''): CardExtras {
  const visible = !!profile && !profile.protectedConfig;
  const visibleExit = visible && !!exit && !exit.protectedConfig;
  let usage = '';
  if (visible && profile && (profile.total || profile.upload || profile.download || profile.unlimited)) {
    const limit = noQuotaLimit(profile) ? '∞' :
      (profile.total ? usageSize(profile.total) : '');
    usage = usageSize(profile.upload + profile.download) + (limit ? ' / ' + limit : '');
  }
  const enabled = CARD_ACTIONS.filter((key: string): boolean => CARD_OPTIONS[key].enabled(config));
  const selected = config.chainNode ?? AUTO_NODE;
  return {
    noticeNames: config.noticeNames === true, noticeSpeed: config.noticeSpeed !== false,
    profile: visible ? cardLabel(profile?.name ?? '') : '', usage: usage,
    exit: exit ? { version: exit.updatedAt, names: visibleExit ? exit.nodes : [],
      selected: visibleExit ? selected : '', active: visibleExit && selected !== AUTO_NODE ? selected :
        (visibleExit && exit.nodes.includes(active) ? active : '') } : undefined,
    ping: (exit ? visibleExit : visible) && delay > 0 ? Math.round(delay) + ' ms' : '',
    remote: !!profile?.remote, enabled: enabled, feedback: feedback
  };
}

interface CardDelivery {
  context: common.Context;
  status: CardStatus;
  retry: boolean;
}

const RETRY_DELAYS: number[] = [400, 1200, 3000];

export class SwitchCards {
  private latest?: CardDelivery;
  private sending: boolean = false;
  // Idle cards get no traffic updates to clear newly hidden names.
  private readonly edited: Set<string> = new Set<string>();
  private readonly pending: Set<string> = new Set<string>();
  private retries: number = 0;
  private retryTimer: number = -1;
  private lastCount: number = -1;
  private cacheUntil: number = 0;
  private forms: formInfo.RunningFormInfo[] = [];
  private language: string = '';
  private english: boolean = false;

  syncLanguage(context: common.Context): boolean {
    if (!this.language) {
      this.language = savedCardLanguage(context);
    }
    const choice = AppStorage.get<string>('hdyLanguage');
    if (choice && choice !== this.language) {
      this.language = choice;
      saveCardLanguage(context, choice);
    }
    const old = this.english;
    this.english = cardEnglish(this.language);
    return old !== this.english;
  }

  preferencesChanged(id: string): void {
    this.edited.add(id);
    this.retries = 0;
  }

  update(context: common.Context, value: CardStatus, force: boolean = false): void {
    clearTimeout(this.retryTimer);
    this.retryTimer = -1;
    if (this.syncLanguage(context) || force) {
      this.cacheUntil = 0;
    }
    this.latest = { context: context, status: value, retry: false };
    if (!this.sending) {
      this.flush();
    }
  }

  private retry(delivery: CardDelivery, busy: boolean): void {
    this.cacheUntil = 0;
    if (this.retries >= RETRY_DELAYS.length) {
      // A removed form will never reappear. Do not poll on later traffic samples.
      this.edited.clear();
      if (busy) {
        this.retries = 0; // A terminal state must still replace any spinners.
      } else {
        this.pending.clear();
      }
      return;
    }
    const timer: number = setTimeout((): void => {
      if (this.retryTimer === timer) {
        this.retryTimer = -1;
        this.latest = { context: delivery.context, status: delivery.status, retry: true };
        this.flush();
      }
    }, RETRY_DELAYS[this.retries++]);
    this.retryTimer = timer;
  }

  private async flush(): Promise<void> {
    this.sending = true;
    while (this.latest) {
      const delivery = this.latest;
      const context = delivery.context;
      const status = delivery.status;
      const busy = status.state === 'starting' || status.state === 'stopping';
      this.latest = undefined;
      try {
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
          if (delivery.retry && !this.edited.has(id) && (busy || !this.pending.has(id))) {
            continue;
          }
          const ticket = readTicket(context, id);
          if (!ticket) {
            continue;
          }
          try {
            const preferences = readCardPreferences(context, id, ticket);
            const extras = status.extras;
            const buttons = displayedButtons(preferences.buttons, form.dimension);
            await formProvider.updateForm(id, formBindingData.createFormBindingData({
              instance: id, ticket: ticket, formDimension: form.dimension, state: status.state,
              node: preferences.hideNode ? '' : status.node, up: status.up, down: status.down, proxy: status.proxy,
              profile: preferences.details ? cardLabel(extras?.profile ?? '') : '',
              usage: preferences.details ? extras?.usage ?? '' : '',
              ping: extras?.ping ?? '', remote: extras?.remote ?? false,
              feedback: extras?.feedback ?? '', buttons: buttons, english: this.english,
              captions: cardCaptions(buttons, status.proxy, this.english, form.dimension),
              spoken: cardCaptions(buttons, status.proxy, this.english, form.dimension, true),
              enabled: buttons.filter((key: string): boolean => extras?.enabled.includes(key) ?? false)
            }));
            // An older frame in flight cannot acknowledge a newer edit.
            if (!this.latest) {
              this.edited.delete(id);
            }
            if (busy) {
              this.pending.add(id);
              this.retries = 0;
            } else {
              this.pending.delete(id);
            }
            count++;
          } catch (reason) {
            this.cacheUntil = 0;
            hilog.warn(0, 'Hiddify', 'Card update failed code=%{public}d', (reason as BusinessError)?.code ?? 0);
          }
        }
        if (!delivery.retry && this.lastCount !== count && !this.latest) {
          this.lastCount = count;
          hilog.info(0, 'Hiddify', 'Card targets=%{public}d', count);
        }
      } catch (reason) {
        hilog.warn(0, 'Hiddify', 'Card lookup failed code=%{public}d', (reason as BusinessError)?.code ?? 0);
      }
      if (!this.latest && (this.edited.size > 0 || (!busy && this.pending.size > 0))) {
        this.retry(delivery, busy);
      }
    }
    this.sending = false;
  }
}
