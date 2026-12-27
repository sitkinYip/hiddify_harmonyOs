import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { i18n } from '@kit.LocalizationKit';
import { CARD_ACTIONS, readTicket, ticketFile } from './SystemActions';

export interface CardPreferences {
  buttons: string[];
  details: boolean;
  hideNode: boolean;
}

interface CardRecord extends CardPreferences {
  ticket: string;
}

// A new form can be added while EntryAbility and its AppStorage are absent.
// Mirror only the language choice, never any app or profile settings.
function languagePath(context: common.Context): string {
  return context.getApplicationContext().filesDir + '/hdy-card-language';
}

export function savedCardLanguage(context: common.Context): string {
  try {
    const choice = fileIo.readTextSync(languagePath(context));
    return choice === 'en' || choice === 'zh' ? choice : 'system';
  } catch {
    return 'system';
  }
}

export function saveCardLanguage(context: common.Context, choice: string): void {
  try {
    const f = fileIo.openSync(languagePath(context),
      fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(f.fd, choice === 'en' || choice === 'zh' ? choice : 'system');
    } finally {
      fileIo.closeSync(f);
    }
  } catch {
    // A fresh card may use the system language until the app publishes again.
  }
}

export function cardEnglish(choice: string): boolean {
  if (choice !== 'system') {
    return choice === 'en';
  }
  try {
    return !i18n.System.getSystemLanguage().toLowerCase().startsWith('zh');
  } catch {
    return false;
  }
}

export function defaultCardPreferences(): CardPreferences {
  return { buttons: [], details: false, hideNode: false };
}

export function normalizeButtons(raw: string[]): string[] {
  const valid: string[] = [];
  if (Array.isArray(raw)) {
    for (const key of raw) {
      if (CARD_ACTIONS.includes(key) && !valid.includes(key)) {
        valid.push(key);
      }
    }
  }
  return valid;
}

export function readCardPreferences(context: common.Context, id: string, ticket: string): CardPreferences {
  try {
    const raw = fileIo.readTextSync(ticketFile(context, id) + '.options');
    const value = JSON.parse(raw) as CardRecord;
    if (ticket && value.ticket === ticket && Array.isArray(value.buttons) &&
      typeof value.details === 'boolean' && typeof value.hideNode === 'boolean') {
      return { buttons: normalizeButtons(value.buttons), details: value.details, hideNode: value.hideNode };
    }
  } catch (reason) {
    // Only a new or pre-customization card has no options file (ENOENT).
    if (ticket && (reason as BusinessError)?.code === 13900002) {
      return defaultCardPreferences();
    }
  }
  // A retired ticket, unreadable file or damaged record cannot grant display access.
  return { buttons: [], details: false, hideNode: true };
}

export function saveCardPreferences(context: common.Context, id: string, ticket: string, options: CardPreferences): void {
  if (!ticket || readTicket(context, id) !== ticket) {
    throw new Error('卡片已被移除');
  }
  // The ticket binds display permissions to this instance even if the host
  // later recycles its numeric ID. Do not persist any profile or node data.
  const path = ticketFile(context, id) + '.options';
  const temp = path + '.tmp';
  const raw = JSON.stringify({ ticket: ticket, buttons: normalizeButtons(options.buttons),
    details: options.details, hideNode: options.hideNode });
  try {
    const f = fileIo.openSync(temp, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
    try {
      if (fileIo.writeSync(f.fd, raw) !== raw.length) {
        throw new Error('写入未完成');
      }
    } finally {
      fileIo.closeSync(f);
    }
    fileIo.renameSync(temp, path);
  } catch {
    try {
      fileIo.unlinkSync(temp);
    } catch {
      // Nothing was created.
    }
    throw new Error('卡片设置未保存');
  }
}

export function deleteCardPreferences(context: common.Context, id: string): void {
  try {
    fileIo.unlinkSync(ticketFile(context, id) + '.options');
  } catch {
    // Not configured.
  }
}

export function cardSize(dimension: number): string {
  return dimension === 3 ? '2 × 4' : dimension === 1 ? '1 × 2' : '2 × 2';
}

export function cardButtonLimit(dimension: number): number {
  return dimension === 3 ? 7 : dimension === 2 ? 3 : 1;
}

export function displayedButtons(choices: string[], dimension: number): string[] {
  return choices.slice(0, cardButtonLimit(dimension));
}
