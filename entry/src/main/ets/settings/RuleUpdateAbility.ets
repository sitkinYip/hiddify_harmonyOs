import { workScheduler, WorkSchedulerExtensionAbility } from '@kit.BackgroundTasksKit';
import { checkLibraries, RULE_WORK_ID } from './RuleSchedule';
import { COMMAND, notify, Signal } from '../vpn/VpnChannel';

export default class RuleUpdateAbility extends WorkSchedulerExtensionAbility {
  private ticket: number = 0;

  onWorkStart(work: workScheduler.WorkInfo): void {
    if (work.workId === RULE_WORK_ID) {
      const job = ++this.ticket;
      const bundle = this.context.applicationInfo.name;
      checkLibraries(this.context, (): boolean => job !== this.ticket).then((changed: boolean): void => {
        if (changed) {
          notify(bundle, COMMAND, '', Signal.RulesUpdated);
        }
      });
    }
  }

  onWorkStop(work: workScheduler.WorkInfo): void {
    if (work.workId === RULE_WORK_ID) {
      ++this.ticket;
    }
  }
}
