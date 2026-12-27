import { process } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { socket } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CLIENTS, ProbeFailure, TAG, Trial, TRIALS, verifiedVpn } from './DeviceFixture';

async function attempt(trial: Trial, netId: number, active: () => boolean): Promise<void> {
  const vpn = verifiedVpn();
  if (!active() || vpn.netId !== netId) {
    throw new ProbeFailure('vpn-changed');
  }
  const tcp = trial.tcp ? socket.constructTCPSocketInstance() : undefined;
  const udp = trial.tcp ? undefined : socket.constructUDPSocketInstance();
  const client = tcp ?? udp;
  if (!client) {
    throw new ProbeFailure('socket');
  }
  let stage = 'bind-local';
  let failure: ProbeFailure | undefined = undefined;
  try {
    await client.bind(trial.local);
    stage = 'bind-vpn';
    await vpn.bindSocket(client);
    stage = 'local-address';
    const local = await client.getLocalAddress();
    if (local?.address?.toLowerCase() !== trial.local.address || local.port !== trial.local.port) {
      throw new ProbeFailure('local-mismatch');
    }
    stage = 'recheck';
    if (!active() || verifiedVpn().netId !== netId) {
      throw new ProbeFailure('vpn-changed');
    }
    if (tcp) {
      try {
        await tcp.connect({ address: trial.remote, timeout: 800 });
      } catch {
        // We expect a timeout. Only the observer can attest receipt of a SYN.
        return;
      }
      throw new ProbeFailure('connected');
    } else if (udp) {
      stage = 'send-udp';
      await udp.send({ address: trial.remote, data: 'H' });
      await new Promise<void>((resolve) => { setTimeout(resolve, 400); });
    }
  } catch (err) {
    failure = err instanceof ProbeFailure ? err : new ProbeFailure(stage, (err as BusinessError)?.code);
    throw failure;
  } finally {
    try {
      await client.close();
    } catch (reason) {
      if (!failure) {
        throw new ProbeFailure('close', (reason as BusinessError)?.code);
      }
    }
  }
}

export async function send(bundle: string, uid: number, active: () => boolean): Promise<string> {
  const index = CLIENTS.indexOf(bundle);
  if (index < 0 || uid <= 0 || uid !== process.uid || !active()) {
    return '未发送';
  }
  let label = index === 0 ? 'A' : 'B';
  let stage = 'verify';
  try {
    const netId = verifiedVpn().netId;
    for (const trial of TRIALS) {
      if (trial.client === index) {
        label = trial.label;
        stage = 'open-socket';
        await attempt(trial, netId, active);
      }
    }
    return '已尝试 4 组样本，请核对 VPN 收包记录。';
  } catch (err) {
    const status = err instanceof ProbeFailure ? err.message : new ProbeFailure(stage, (err as BusinessError)?.code).message;
    hilog.warn(0, TAG, '%{public}s', label + ' stopped=' + status);
    return label + ' 已停止（' + status + '）';
  }
}
