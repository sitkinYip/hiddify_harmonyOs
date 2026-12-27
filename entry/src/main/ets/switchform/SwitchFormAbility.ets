import { Want } from '@kit.AbilityKit';
import { FormExtensionAbility, formBindingData, formInfo, formProvider } from '@kit.FormKit';
import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
import { readTicket, ticketFile } from './SystemActions';

export default class SwitchFormAbility extends FormExtensionAbility {
  private bind(id: string, dimension: number = 0): formBindingData.FormBindingData {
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
    if (dimension) {
      return formBindingData.createFormBindingData({ instance: id, ticket: ticket, formDimension: dimension });
    }
    return formBindingData.createFormBindingData({ instance: id, ticket: ticket });
  }

  onAddForm(want: Want): formBindingData.FormBindingData {
    const id = String(want.parameters?.[formInfo.FormParam.IDENTITY_KEY] ?? '');
    try {
      if (/^[0-9]{1,25}$/.test(id)) {
        return this.bind(id, Number(want.parameters?.[formInfo.FormParam.DIMENSION_KEY] ?? 2));
      }
    } catch {
      // A card without a ticket can still open the app but cannot change a connection.
    }
    return formBindingData.createFormBindingData({});
  }

  onUpdateForm(formId: string): void {
    try {
      formProvider.updateForm(formId, this.bind(formId)).catch((): void => {});
    } catch {
      return;
    }
  }

  onRemoveForm(formId: string): void {
    try {
      fileIo.unlinkSync(ticketFile(this.context, formId));
    } catch {
      return;
    }
  }
}
