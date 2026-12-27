import { socket } from '@kit.NetworkKit';
import { fixtureNet, Sample, SAMPLES } from './OwnerFixture';

async function attempt(sample: Sample, netId: number, active: () => boolean): Promise<string> {
  const net = fixtureNet();
  if (!net || net.netId !== netId || !active()) {
    return '未发送';
  }
  const tcp = sample.tcp ? socket.constructTCPSocketInstance() : undefined;
  const udp = sample.tcp ? undefined : socket.constructUDPSocketInstance();
  const client = tcp ?? udp;
  if (!client) {
    return '未发送';
  }
  try {
    // Bind both the controlled source and this one socket to the fixture VPN.
    // The test never changes the default or the application's network.
    await client.bind(sample.local);
    await net.bindSocket(client);
    const bound = await client.getLocalAddress();
    if (bound.address.toLowerCase() !== sample.local.address || bound.port !== sample.local.port ||
      !active() || fixtureNet()?.netId !== netId) {
      return '未发送';
    }
    if (tcp) {
      // The extension only reads and drops SYN packets. A completed connection
      // is never the expected result and must stop the rest of the test.
      try {
        await tcp.connect({ address: sample.remote, timeout: 800 });
        return '意外接通';
      } catch {
        return '已尝试';
      }
    } else if (udp) {
      await udp.send({ address: sample.remote, data: 'H' });
      await new Promise<void>((resolve) => { setTimeout(resolve, 300); });
      return '已尝试';
    }
    return '未发送';
  } catch {
    return '绑定或发送失败';
  } finally {
    await client.close().catch((): void => {});
  }
}

export async function sendSamples(active: () => boolean): Promise<string> {
  const net = fixtureNet();
  if (!active() || !net) {
    return '未发送。需仅有测试 VPN，且两个主机路由和网卡地址都匹配。';
  }
  const progress: string[] = [];
  for (const sample of SAMPLES) {
    let result: string;
    try {
      result = await attempt(sample, net.netId, active);
    } catch {
      result = '绑定或发送失败';
    }
    progress.push(sample.label + ' ' + result);
    if (result !== '已尝试') {
      break;
    }
  }
  return progress.join('\n') + '\n首包结果以 HdyOwnerVpn 日志为准。';
}
