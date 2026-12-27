import { common } from '@kit.AbilityKit';
import { workScheduler } from '@kit.BackgroundTasksKit';
import { AppSettings, loadSettings, libraryUsed, LIBRARY_GROUPS } from './SettingsStore';
import { LIBRARY_UPDATED, updateLibrary } from './BuiltinRules';

export const RULE_WORK_ID = 8261;
const WORK_INTERVAL = 6 * 3600000;
const CHECK_INTERVAL = 15 * 60000;

export function autoLibraries(config: AppSettings): boolean {
  return (config.ruleUpdateHours ?? 120) > 0 && LIBRARY_GROUPS.some(group => libraryUsed(group, config));
}

export async function checkLibraries(context: common.Context,
  stopped: () => boolean = (): boolean => false): Promise<boolean> {
  let changed = false;
  if (stopped()) {
    return false;
  }
  let initial: AppSettings;
  try {
    initial = await loadSettings(context);
  } catch {
    return false;
  }
  const groups = LIBRARY_GROUPS.filter(group => libraryUsed(group, initial));
  for (const group of groups) {
    if (stopped()) {
      break;
    }
    try {
      const settings = group === groups[0] ? initial : await loadSettings(context);
      if (!autoLibraries(settings)) {
        break;
      }
      if (libraryUsed(group, settings)) {
        if (await updateLibrary(context, group, settings, stopped) === LIBRARY_UPDATED) {
          changed = true;
        }
      }
    } catch {
      // Per-library errors are visible in the editor. A failed download
      // must not prevent the other library from getting its own update.
    }
  }
  return changed;
}

export async function registeredWork(): Promise<workScheduler.WorkInfo | undefined> {
  try {
    return await workScheduler.getWorkStatus(RULE_WORK_ID);
  } catch {
    return undefined;
  }
}

let registration: Promise<boolean> = Promise.resolve(true);

async function register(bundle: string, enabled: boolean): Promise<boolean> {
  const current = await registeredWork();
  const name = 'RuleUpdateAbility';
  try {
    if (current) {
      if (enabled && current.abilityName === name && current.isRepeat &&
        current.repeatCycleTime === WORK_INTERVAL && current.isPersisted &&
        current.networkType === workScheduler.NetworkType.NETWORK_TYPE_ANY) {
        return true;
      }
      workScheduler.stopWork(current, true);
    }
    if (enabled) {
      workScheduler.startWork({
        workId: RULE_WORK_ID, bundleName: bundle, abilityName: name,
        isPersisted: true, isRepeat: true, repeatCycleTime: WORK_INTERVAL,
        networkType: workScheduler.NetworkType.NETWORK_TYPE_ANY
      });
    }
    return true;
  } catch {
    return false;
  }
}

// Serialize changes to the single OS registration even on rapid toggles.
// The worker also checks committed settings before any network request.
export class RuleSchedule {
  private timer: number = -1;
  private stopped: boolean = false;
  private generation: number = 0;
  private targets: string = '';
  private requested: boolean | undefined = undefined;
  private readonly onRulesUpdated?: () => void;

  constructor(onRulesUpdated?: () => void) {
    this.onRulesUpdated = onRulesUpdated;
  }

  configure(context: common.Context, config: AppSettings, visible: boolean): void {
    const enabled = autoLibraries(config);
    if (this.requested !== enabled) {
      this.requested = enabled;
      const bundle = context.applicationInfo.name;
      registration = registration.then((): Promise<boolean> => register(bundle, enabled));
      registration.then((ok: boolean): void => {
        if (!ok && this.requested === enabled) {
          this.requested = undefined;
        }
      });
    }
    const targets = LIBRARY_GROUPS.filter(group => libraryUsed(group, config)).join(',') + String(config.ruleUpdateHours);
    if (!enabled || !visible) {
      this.stop();
    } else if (this.stopped || this.targets !== targets) {
      this.stop();
      this.targets = targets;
      this.stopped = false;
      this.arm(context, 2500);
    }
  }

  stop(): void {
    this.stopped = true;
    this.generation++;
    clearTimeout(this.timer);
  }

  private arm(context: common.Context, delay: number): void {
    this.timer = setTimeout((): void => {
      if (!this.stopped) {
        this.arm(context, CHECK_INTERVAL);
        const generation = this.generation;
        checkLibraries(context, (): boolean => this.stopped || this.generation !== generation)
          .then((changed: boolean): void => {
            // A completed first library remains published even when the second
            // check is cancelled. Re-read the active settings once for both.
            if (changed) {
              this.onRulesUpdated?.();
            }
          });
      }
    }, delay);
  }
}
