import { hiAppEvent, hilog } from '@kit.PerformanceAnalysisKit';
import { VpnFault, VpnIncidents } from './VpnIncidents';
import { observedVpnFault } from './VpnLiveness';

interface ExitInfo {
  process_name?: string;
  kill_reason?: string;
  pid?: string;
  pss?: string | number;
  rss?: string | number;
}

interface FaultParams {
  time: number;
  reason?: string;
  bundle_name?: string;
  process_name?: string;
  pid?: number;
  crash_type?: string;
  resource_type?: string;
  last_exit_detail_info?: string | ExitInfo;
}

function exitInfo(raw?: string | ExitInfo): ExitInfo | undefined {
  if (typeof raw !== 'string') {
    return raw;
  }
  if (raw.length > 16384) {
    return undefined;
  }
  try {
    return JSON.parse(raw) as ExitInfo;
  } catch {
    return undefined;
  }
}

function classifyExit(reason: string): VpnFault | undefined {
  switch (reason) {
    case 'Upgrade': case 'UserRequest': case 'Uninstall': case 'Restart':
    case 'PermissionUpdate': case 'KillProcess': case 'KillApplication':
    case 'Logout': case 'aaForceStop': case 'signalExit':
      return undefined;
    case 'LowMemoryKill': return VpnFault.LowMemoryKill;
    case 'SwapFull': return VpnFault.SwapFull;
    case 'OomKiller': return VpnFault.OomKiller;
    case 'ResourceLeak(PSSLeak)': return VpnFault.PssLimit;
    case 'ResourceLeak(PSSSoftLeak)': return VpnFault.PssSoftLimit;
    case 'RssThresholdKiller': return VpnFault.RssLimit;
    case 'ResourceLeak(VMALeak)': return VpnFault.VmaLimit;
    case 'JsHeapSleepCleanKill': return VpnFault.JsHeapLimit;
    case 'ResourceLeak(FDLeak)': return VpnFault.FdLimit;
    case 'ResourceLeak(ThreadLeak)': case 'ThreadKiller': case 'TooManyReadyThreads': return VpnFault.ThreadLimit;
    case 'CPUHighload': return VpnFault.CpuLimit;
    case 'PowerSaveClean': return VpnFault.Power;
    case 'HighTemperature': return VpnFault.Temperature;
    case 'CppCrash': return VpnFault.Crash;
    case 'JsError': return VpnFault.Script;
    case 'AppFreeze': case 'ThreadBlock6S': case 'AppInputBlock': return VpnFault.Freeze;
    case 'LifecycleTimeout': return VpnFault.Lifecycle;
    case 'MaliciousContinuousTaskActive': case 'TransientTaskTimeout': return VpnFault.BackgroundTask;
    case 'OnRemoteDied': return VpnFault.RemoteDied;
    case 'signalKill': return VpnFault.Signal;
    default: return VpnFault.Unknown;
  }
}

// System events can be delivered after a new connection or at the next launch.
// They are evidence for the local journal only, never a signal to reconnect.
function classify(info: hiAppEvent.AppEventInfo, bundle: string, data?: ExitInfo): VpnFault | undefined {
  const params = info.params as FaultParams;
  if (!params || (params.bundle_name && params.bundle_name !== bundle)) {
    return undefined;
  }
  // calling_process_name and calling_pid refer to the sender of the signal.
  const name = data?.process_name || params.process_name;
  if (name ? name !== bundle + ':vpn' : !observedVpnFault(Number(data?.pid ?? params.pid), params.time)) {
    return undefined;
  }
  switch (info.name) {
    case hiAppEvent.event.APP_KILLED:
      return classifyExit(params.reason || data?.kill_reason || '');
    case hiAppEvent.event.APP_CRASH:
      return params.crash_type === 'JsError' ? VpnFault.Script : VpnFault.Crash;
    case hiAppEvent.event.APP_FREEZE:
      return VpnFault.Freeze;
    case hiAppEvent.event.RESOURCE_OVERLIMIT:
      switch (params.resource_type) {
        case 'fd': return VpnFault.FdWarning;
        case 'thread': return VpnFault.ThreadWarning;
        case 'pss_memory': case 'js_heap': return VpnFault.MemoryWarning;
        default: return VpnFault.OtherWarning;
      }
    default: return undefined;
  }
}

export class VpnFaultWatch {
  private watcher?: hiAppEvent.Watcher;

  start(bundle: string, history: VpnIncidents): void {
    if (this.watcher || !bundle) {
      return;
    }
    try {
      const names = [hiAppEvent.event.APP_KILLED, hiAppEvent.event.APP_CRASH,
        hiAppEvent.event.APP_FREEZE, hiAppEvent.event.RESOURCE_OVERLIMIT];
      const watcher: hiAppEvent.Watcher = {
        name: 'hdyVpnFaults',
        appEventFilters: [{ domain: hiAppEvent.domain.OS, names: names }],
        onReceive: (domain: string, groups: hiAppEvent.AppEventGroup[]): void => {
          if (this.watcher !== watcher || domain !== hiAppEvent.domain.OS) {
            return;
          }
          for (const group of groups) {
            for (const info of group.appEventInfos) {
              const params = info.params as FaultParams;
              const data = info.name === hiAppEvent.event.APP_KILLED ? exitInfo(params?.last_exit_detail_info) : undefined;
              const fault = classify(info, bundle, data);
              if (fault !== undefined) {
                history.systemFault(fault, params.time, data?.pss, data?.rss);
              }
            }
          }
        }
      };
      this.watcher = watcher;
      if (!hiAppEvent.addWatcher(watcher)) {
        this.watcher = undefined;
        hilog.warn(0, 'Hiddify', 'VPN system event watcher rejected');
        return;
      }
      hilog.info(0, 'Hiddify', 'VPN system event watcher ready');
    } catch {
      this.watcher = undefined;
      hilog.warn(0, 'Hiddify', 'VPN system event watcher unavailable');
    }
  }

  stop(): void {
    const watcher = this.watcher;
    this.watcher = undefined;
    if (watcher) {
      try {
        hiAppEvent.removeWatcher(watcher);
      } catch {
        // Never delay owner teardown for diagnostic reporting.
      }
    }
  }
}
