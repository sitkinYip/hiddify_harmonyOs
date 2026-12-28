import { common, Want } from '@kit.AbilityKit';
import { process } from '@kit.ArkTS';
import { commonEventManager } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { releaseOwner } from './VpnOwner';

export const TUN_ADDRESS = '172.19.0.1';
export const TUN_ADDRESS6 = 'fdfe:dcba:9876::1';
export const VPN_DNS = '172.19.0.2';
export const COMMAND = 'hiddify.vpn.COMMAND';
export const STATUS = 'hiddify.vpn.STATUS';

export enum Signal {
  Query = 1,
  Activate,
  Stop,
  Awaiting,
  Starting,
  Ready,
  Closing,
  Closed,
  Stats,
  OwnerExit,
  CheckReply,
  Reply,
  NodeRequest,
  NodeResult,
  Network,
  Visibility,
  Verified,
  AutoReady,
  Reload,
  Reloading,
  Blocked,
  Fault,
  RulesUpdated,
  Guarding,
  VpnLogin,
  RequestOwner,
  ConfirmOwner,
  ProviderChoice,
  PeerAck
}

export function validVpnId(id: string): boolean {
  return /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id);
}

export function vpnWant(bundle: string, session: string): Want {
  return { bundleName: bundle, abilityName: 'HiddifyVpnAbility', parameters: { session: session, owner: process.pid } };
}

let localExit: (() => void) | undefined = undefined;

export function onProxyExit(stop?: () => void): void {
  localExit = stop;
}

// UIAbility destruction is distinct from onBackground and page re-creation.
export function stopVpnOnExit(context: common.UIAbilityContext): void {
  localExit?.();
  notify(context.applicationInfo.name, COMMAND, process.pid.toString(), Signal.OwnerExit);
  releaseOwner();
}

// Both subscription and delivery are restricted to the caller's own bundle.
export async function listen(bundle: string, event: string,
  receive: (message: commonEventManager.CommonEventData) => void): Promise<commonEventManager.CommonEventSubscriber> {
  let subscriber: commonEventManager.CommonEventSubscriber | undefined = undefined;
  try {
    subscriber = commonEventManager.createSubscriberSync({ events: [event], publisherBundleName: bundle });
    await commonEventManager.subscribeToEvent(subscriber, receive);
    return subscriber;
  } catch {
    unlisten(subscriber);
    throw new Error('VPN event subscription failed');
  }
}

export function unlisten(subscriber?: commonEventManager.CommonEventSubscriber): void {
  if (subscriber) {
    try {
      commonEventManager.unsubscribe(subscriber);
    } catch {
      hilog.warn(0x0000, 'VpnChannel', 'Could not release event subscription');
    }
  }
}

export function notify(bundle: string, event: string, session: string, signal: Signal, detail: string = '',
  marker: string = '', expectGuard: boolean = false): void {
  try {
    const parameters: Record<string, Object> = { 'detail': detail, 'marker': marker };
    if (expectGuard) {
      parameters['expectGuard'] = true;
    }
    commonEventManager.publish(event, {
      bundleName: bundle, code: signal, data: session, parameters: parameters
    }, (err) => {
      if (err) {
        hilog.warn(0x0000, 'VpnChannel', 'Event delivery error %{public}d', err.code);
      }
    });
  } catch {
    hilog.warn(0x0000, 'VpnChannel', 'Could not publish VPN event');
  }
}
