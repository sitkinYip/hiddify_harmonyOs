import { AbilityConstant, common, Want, wantConstant } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { formInfo } from '@kit.FormKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

export function ticketFile(context: common.Context, id: string): string {
  if (!/^[0-9]{1,25}$/.test(id)) {
    throw new Error('卡片编号无效');
  }
  return context.getApplicationContext().filesDir + '/hdy-switch-' + id;
}

export function readTicket(context: common.Context, id: string): string {
  try {
    const text = fileIo.readTextSync(ticketFile(context, id));
    return /^[a-f0-9-]{36}$/i.test(text) ? text : '';
  } catch {
    return '';
  }
}

export interface SystemAction {
  op: string;
  session: string;
  time: number;
}

const PENDING = 'hdyPendingSystemAction';
const NOTICE = 'hdyPendingNoticeStop';

function enqueue(op: string, session: string = ''): boolean {
  if (!['connect', 'disconnect', 'toggle'].includes(op)) {
    return false;
  }
  const pending: SystemAction = { op: op, session: session, time: Date.now() };
  // A stale notification must not replace a launcher command while the
  // window is waiting to resume. Validate its session once the core is ready.
  AppStorage.setOrCreate<SystemAction>(session ? NOTICE : PENDING, pending);
  if (!session) {
    AppStorage.delete(NOTICE);
  }
  AppStorage.setOrCreate<number>('hdySystemAction', (AppStorage.get<number>('hdySystemAction') ?? 0) + 1);
  hilog.info(0, 'Hiddify', 'System action queued %{public}s', session ? 'notice' : op);
  return true;
}

// Some warm launches only provide the system-assigned Want fields.
// The framework overwrites callerBundleName and restricts LAUNCH_REASON_MESSAGE
// to callers with SET_LAUNCH_REASON_MESSAGE. Never trust hdyAction alone.
function desktopShortcut(want: Want, launch: AbilityConstant.LaunchParam): boolean {
  const reason = AbilityConstant.REASON_MESSAGE_DESKTOP_SHORTCUT;
  const caller = want.parameters?.['ohos.aafwk.param.callerBundleName'];
  return launch.launchReasonMessage === reason ||
    want.parameters?.[wantConstant.Params.LAUNCH_REASON_MESSAGE] === reason ||
    caller === 'com.ohos.sceneboard';
}

// EntryAbility is exported for subscription links. Never treat arbitrary
// explicit Wants, deep links, or a stale notification as VPN commands.
export function receiveSystemAction(context: common.Context, want: Want, launch: AbilityConstant.LaunchParam): boolean {
  const args = want.parameters;
  if (!args || want.uri || want.deviceId) {
    return false;
  }
  let op = '';
  let session = '';
  const raw = args['params'];
  if (typeof args['hdyAction'] === 'string') {
    if (!desktopShortcut(want, launch)) {
      hilog.warn(0, 'Hiddify', 'Shortcut origin not confirmed');
      return false;
    }
    op = args['hdyAction'] as string;
  } else if (typeof args['hdyNoticeStop'] === 'string' && args['hdyNoticeStop']) {
    op = 'disconnect';
    session = args['hdyNoticeStop'] as string;
  } else if (typeof raw === 'string' && raw.length < 2048) {
    try {
      const params = JSON.parse(raw) as Record<string, Object>;
      // On a cold call, the framework includes the RPC arguments in the
      // launch Want as well. Only a legacy router may enqueue a toggle.
      if (params['method'] !== undefined || params['hdyOp'] !== undefined) {
        return false;
      }
      const id = params['hdyCard'];
      const origin = args[formInfo.FormParam.IDENTITY_KEY];
      if (typeof id !== 'string' || (origin !== undefined && String(origin) !== id)) {
        return false;
      }
      const expected = readTicket(context, id);
      if (expected && expected === params['hdyTicket']) {
        op = 'toggle';
      }
    } catch {
      return false;
    }
  }
  return enqueue(op, session);
}

export function takeSystemAction(matches: (session: string) => boolean = (): boolean => false): SystemAction | undefined {
  const notice = AppStorage.get<SystemAction>(NOTICE);
  const valid = notice && matches(notice.session);
  if (notice && !valid) {
    hilog.warn(0, 'Hiddify', 'System action stale notification');
  }
  const action = valid ? notice : AppStorage.get<SystemAction>(PENDING);
  AppStorage.delete(NOTICE);
  AppStorage.delete(PENDING);
  if (action) {
    hilog.info(0, 'Hiddify', 'System action received %{public}s', action.op);
  }
  return action && Date.now() - action.time <= 15000 ? action : undefined;
}
