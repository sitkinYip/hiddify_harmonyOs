import { appManager, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FormExtensionAbility, formBindingData, formInfo, formProvider } from '@kit.FormKit';
import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
import { cardCaptions, readTicket, ticketFile } from './SystemActions';
import { cardEnglish, deleteCardPreferences, displayedButtons, readCardPreferences, savedCardLanguage }
  from './CardPreferences';

export default class SwitchFormAbility extends FormExtensionAbility {
  private ensureTicket(id: string): string {
    let ticket = readTicket(this.context, id);
    if (!ticket) {
      try {
        ticket = util.generateRandomUUID();
        const file = fileIo.openSync(ticketFile(this.context, id),
          fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
        try {
          if (fileIo.writeSync(file.fd, ticket) !== ticket.length) {
            throw new Error('写入未完成');
          }
        } finally {
          fileIo.closeSync(file);
        }
      } catch {
        throw new Error('未能保存卡片');
      }
    }
    return ticket;
  }

  private bind(id: string, ticket: string, dimension: number): formBindingData.FormBindingData {
    if (dimension) {
      const prefs = readCardPreferences(this.context, id, ticket);
      const buttons = displayedButtons(prefs.buttons, dimension);
      const english = cardEnglish(savedCardLanguage(this.context));
      return formBindingData.createFormBindingData({ instance: id, ticket: ticket, formDimension: dimension,
        buttons: buttons, english: english, captions: cardCaptions(buttons, false, english, dimension),
        spoken: cardCaptions(buttons, false, english, dimension, true) });
    }
    return formBindingData.createFormBindingData({ instance: id, ticket: ticket });
  }

  onAddForm(want: Want): formBindingData.FormBindingData {
    const id = String(want.parameters?.[formInfo.FormParam.IDENTITY_KEY] ?? '');
    try {
      if (/^[0-9]{1,25}$/.test(id)) {
        const ticket = this.ensureTicket(id);
        const first = this.bind(id, ticket, Number(want.parameters?.[formInfo.FormParam.DIMENSION_KEY] ?? 2));
        this.reconcile(id, ticket, false);
        return first;
      }
    } catch {
      // A card without a ticket can still open the app but cannot change a connection.
    }
    return formBindingData.createFormBindingData({});
  }

  onUpdateForm(formId: string): void {
    if (!/^[0-9]{1,25}$/.test(formId)) {
      return;
    }
    try {
      this.reconcile(formId, this.ensureTicket(formId), true);
    } catch {
      return;
    }
  }

  // On a package upgrade the launcher can restore a previous live frame
  // even though both the tunnel and the UI are gone. Never infer "off"
  // from an unavailable process list, or overwrite a running controller.
  private async reconcile(id: string, ticket: string, refresh: boolean): Promise<void> {
    let idle = false;
    try {
      const bundle = this.context.applicationInfo.name;
      const processes = await appManager.getRunningProcessInformation();
      idle = !!bundle && processes.some(item => item.processName === bundle + ':form') &&
        !processes.some(item => item.processName === bundle || item.processName === bundle + ':vpn');
    } catch {
      // The next owner update remains authoritative.
    }
    if (!ticket || (!refresh && !idle) || readTicket(this.context, id) !== ticket) {
      return;
    }
    try {
      const data = idle ? formBindingData.createFormBindingData({ instance: id, ticket: ticket,
        state: 'off', up: '—', down: '—', ping: '', feedback: '' }) :
        formBindingData.createFormBindingData({ instance: id, ticket: ticket });
      await formProvider.updateForm(id, data);
      hilog.info(0, 'Hiddify', 'Card restore idle=%{public}d', idle ? 1 : 0);
    } catch {
      hilog.warn(0, 'Hiddify', 'Card restore unavailable');
    }
  }

  onRemoveForm(formId: string): void {
    deleteCardPreferences(this.context, formId);
    try {
      fileIo.unlinkSync(ticketFile(this.context, formId));
    } catch {
      return;
    }
  }
}
