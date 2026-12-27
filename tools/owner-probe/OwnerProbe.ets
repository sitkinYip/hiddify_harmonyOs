// Standalone emulator test. No VPN start, system routing changes or external traffic.
import { bundleManager } from '@kit.AbilityKit';
import { process } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { connection, socket } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

function inspectOwner(local: connection.NetAddress, remote: connection.NetAddress, tcp: boolean): string {
  if (!local.port || !remote.port) {
    return 'no-port';
  }
  let phase = 'lookup';
  try {
    const protocol = tcp ? connection.ProtocolType.PROTO_TYPE_TCP : connection.ProtocolType.PROTO_TYPE_UDP;
    const owner = connection.getConnectOwnerUidSync(protocol, local, remote);
    if (owner < 0) {
      return 'unknown';
    }
    if (owner !== process.uid) {
      return 'wrong-owner';
    }
    phase = 'bundle';
    return bundleManager.getBundleNameByUidSync(owner) === 'com.example.hdyownerprobe' ? 'self' : 'wrong-bundle';
  } catch (reason) {
    return phase + '-' + String((reason as BusinessError).code);
  }
}

async function probeTcp(loop: connection.NetAddress): Promise<string> {
  const listener = socket.constructTCPSocketServerInstance();
  const client = socket.constructTCPSocketInstance();
  const accepted: socket.TCPSocketConnection[] = [];
  listener.on('connect', (peer: socket.TCPSocketConnection): void => { accepted.push(peer); });
  try {
    await listener.listen(loop);
    const remote = await listener.getLocalAddress();
    await client.bind(loop);
    await client.connect({ address: remote, timeout: 2000 });
    const local = await client.getLocalAddress();
    return inspectOwner(local, remote, true);
  } finally {
    await client.close().catch((): void => {});
    await listener.close().catch((): void => {});
    for (const peer of accepted) {
      await peer.close().catch((): void => {});
    }
  }
}

async function probeUdp(loop: connection.NetAddress): Promise<string> {
  const server = socket.constructUDPSocketInstance();
  const client = socket.constructUDPSocketInstance();
  try {
    await server.bind(loop);
    const remote = await server.getLocalAddress();
    await client.bind(loop);
    const local = await client.getLocalAddress();
    const before = inspectOwner(local, remote, false);
    await client.send({ address: remote, data: 'test' });
    return before + '/' + inspectOwner(local, remote, false);
  } finally {
    await client.close().catch((): void => {});
    await server.close().catch((): void => {});
  }
}

export async function runOwnerProbe(): Promise<string> {
  const lines: string[] = [];
  const families: number[] = [1, 2];
  const protocols: boolean[] = [true, false];
  for (const family of families) {
    for (const tcp of protocols) {
      const loop: connection.NetAddress = { address: family === 1 ? '127.0.0.1' : '::1', family: family, port: 0 };
      let result: string;
      try {
        result = tcp ? await probeTcp(loop) : await probeUdp(loop);
      } catch (reason) {
        result = 'socket-' + String((reason as BusinessError).code);
      }
      const line = (family === 1 ? 'IPv4' : 'IPv6') + ' ' + (tcp ? 'TCP' : 'UDP') + ' ' + result;
      hilog.info(0, 'HdyOwnerProbe', '%{public}s', line);
      lines.push(line);
    }
  }
  return lines.join('\n');
}
