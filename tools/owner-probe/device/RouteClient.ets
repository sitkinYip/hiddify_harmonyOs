// Drop-in Client.ets for the two controlled clients. Only used with the
// Hiddify test policy and its local ACK responder, never the isolated VPN.
import { process } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { connection, socket } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CLIENTS, ProbeFailure } from './DeviceFixture';

const TAG = 'HdyRoutePair';
const LOCAL4 = '172.19.0.1';
const LOCAL6 = 'fdfe:dcba:9876::1';
const REMOTE4 = '192.0.2.174';
const REMOTE6 = '2001:db8:1234:5678:9abc:def0:aaaa:2222';
const PORT = 45080;
const LOOPBACK = '127.0.0.1';
const RELAY_PORT = 39419;
const ACK: number[] = [65, 67, 75];
const TEST4: number[] = [192, 0, 2, 174];
const TEST6: number[] = [32, 1, 13, 184, 18, 52, 86, 120, 154, 188, 222, 240, 170, 170, 34, 34];

function normalized(address: string): string {
  const ip = address.toLowerCase();
  if (ip === 'fdfe:dcba:9876:0:0:0:0:1') {
    return LOCAL6;
  }
  return ip === '0:0:0:0:0:0:0:0' ? '::' : ip;
}

function contains(links: connection.LinkAddress[], address: string, width: number): boolean {
  return links.some((item: connection.LinkAddress): boolean =>
    item.prefixLength === width && normalized(item.address.address) === address);
}

function tunnel(): connection.NetHandle {
  const nets = connection.getAllNetsSync().filter((handle: connection.NetHandle): boolean =>
    connection.getNetCapabilitiesSync(handle).bearerTypes.includes(connection.NetBearType.BEARER_VPN));
  if (nets.length !== 1 || !Number.isSafeInteger(nets[0].netId) || nets[0].netId <= 0) {
    throw new ProbeFailure('vpn-count');
  }
  const props = connection.getConnectionPropertiesSync(nets[0]);
  if (props.interfaceName !== 'vpn-tun') {
    throw new ProbeFailure('vpn-interface');
  }
  if (props.linkAddresses?.length !== 2 || !contains(props.linkAddresses, LOCAL4, 30) ||
    !contains(props.linkAddresses, LOCAL6, 64)) {
    throw new ProbeFailure('vpn-address');
  }
  const routes = props.routes;
  if (routes?.length !== 2 || routes.some((route: connection.RouteInfo): boolean =>
    route.isDefaultRoute !== true || route.hasGateway !== false || !!route.isExcludedRoute ||
      (!!route.interface && route.interface !== props.interfaceName))) {
    throw new ProbeFailure('vpn-routes');
  }
  const targets = routes.map((route: connection.RouteInfo): connection.LinkAddress => route.destination);
  if (!contains(targets, '0.0.0.0', 0) || !contains(targets, '::', 0)) {
    throw new ProbeFailure('vpn-default');
  }
  return nets[0];
}

function verify(active: () => boolean, netId: number): void {
  if (!active() || tunnel().netId !== netId) {
    throw new ProbeFailure('vpn-changed');
  }
}

function failure(stage: string, code: number): string {
  if (stage === 'connect' || stage === 'send' || stage === 'reply') {
    if (code === 2301111 || code === 2301104) {
      return 'blocked';
    }
    if (code === 2301110) {
      return 'timeout';
    }
  }
  return stage + '-error';
}

// A local UDP ASSOCIATE sink. No DNS, forwarding, fragmentation or arbitrary
// replies. Accept exactly one controlled SOCKS5 datagram per active family.
class LocalAck {
  private relay = socket.constructUDPSocketInstance();
  private armed: boolean[] = [false, false];
  private observed: boolean[] = [false, false];
  private open: boolean = false;
  private failed: boolean = false;

  async listen(label: string, netId: number, active: () => boolean): Promise<void> {
    const local: connection.NetAddress = { address: LOOPBACK, family: 1, port: RELAY_PORT };
    try {
      this.relay.on('error', (): void => { this.failed = true; });
      this.relay.on('message', (message: socket.SocketMessageInfo): void => {
        this.respond(label, message, netId, active);
      });
      await this.relay.bind(local);
      const bound = await this.relay.getLocalAddress();
      if (bound.address !== LOOPBACK || bound.port !== RELAY_PORT || this.failed) {
        throw new ProbeFailure('relay-bind');
      }
      verify(active, netId);
      this.open = true;
    } catch {
      throw new ProbeFailure('relay-bind');
    }
  }

  private respond(label: string, message: socket.SocketMessageInfo, netId: number, active: () => boolean): void {
    const peer = message.remoteInfo;
    if (!this.open || this.failed || !active() || peer.address !== LOOPBACK ||
      !Number.isInteger(peer.port) || peer.port < 1 || peer.port > 65535 || peer.port === RELAY_PORT) {
      return;
    }
    const bytes = new Uint8Array(message.message);
    const family = bytes[3] === 1 ? 0 : bytes[3] === 4 ? 1 : -1;
    if (family < 0 || !this.armed[family] || this.observed[family]) {
      return;
    }
    const host = family === 0 ? TEST4 : TEST6;
    const end = 4 + host.length;
    if (bytes.length !== end + 6 || bytes[0] !== 0 || bytes[1] !== 0 || bytes[2] !== 0 ||
      !host.every((octet: number, i: number): boolean => bytes[4 + i] === octet) ||
      bytes[end] * 256 + bytes[end + 1] !== PORT || bytes[end + 2] !== 72 || bytes[end + 3] !== 100 ||
      bytes[end + 4] !== 121 || bytes[end + 5] !== label.charCodeAt(0)) {
      return;
    }
    const response = new Uint8Array(end + 5);
    response.set(bytes.subarray(0, end + 2));
    response.set(ACK, end + 2);
    try {
      verify(active, netId);
      this.observed[family] = true;
      this.relay.send({ address: { address: LOOPBACK, family: 1, port: peer.port }, data: response.buffer })
        .catch((): void => { this.failed = true; });
    } catch {
      this.failed = true;
    }
  }

  arm(ipv6: boolean, enabled: boolean): void {
    this.armed[ipv6 ? 1 : 0] = enabled;
  }

  received(ipv6: boolean): boolean {
    return this.open && !this.failed && this.observed[ipv6 ? 1 : 0];
  }

  async close(): Promise<void> {
    this.open = false;
    try {
      await this.relay.close();
    } catch {
      throw new ProbeFailure('relay-close');
    }
  }
}

async function attempt(label: string, ipv6: boolean, vpn: connection.NetHandle, active: () => boolean,
  relay?: LocalAck): Promise<string> {
  const local: connection.NetAddress = { address: ipv6 ? LOCAL6 : LOCAL4, family: ipv6 ? 2 : 1, port: 0 };
  const remote: connection.NetAddress = { address: ipv6 ? REMOTE6 : REMOTE4, family: ipv6 ? 2 : 1, port: PORT };
  const tcp = relay ? undefined : socket.constructTCPSocketInstance();
  const udp = relay ? socket.constructUDPSocketInstance() : undefined;
  const client = tcp ?? udp;
  if (!client) {
    return 'socket-error';
  }
  let received = 0;
  let stage = 'bind-local';
  let done = false;
  let timer = -1;
  const running = (): boolean => !done && active();
  const transmit = async (): Promise<void> => {
    verify(running, vpn.netId);
    await client.bind(local);
    stage = 'bind-vpn';
    verify(running, vpn.netId);
    await vpn.bindSocket(client);
    stage = 'local';
    const bound = await client.getLocalAddress();
    if (normalized(bound.address) !== local.address || !bound.port) {
      throw new ProbeFailure('local-mismatch');
    }
    if (tcp) {
      stage = 'connect';
      verify(running, vpn.netId);
      await tcp.connect({ address: remote, timeout: 1400 });
      verify(running, vpn.netId);
      stage = 'send';
      await tcp.send({ data: 'Hdy' + label });
    } else if (udp && relay) {
      verify(running, vpn.netId);
      stage = 'send';
      relay.arm(ipv6, true);
      await udp.send({ address: remote, data: 'Hdy' + label });
    }
    stage = 'reply';
  };
  try {
    return await new Promise<string>((resolve) => {
      const finish = (result: string): void => {
        if (!done) {
          done = true;
          resolve(active() ? result : 'cancelled');
        }
      };
      timer = setTimeout((): void => finish(relay?.received(ipv6) ? 'reply-timeout' : 'timeout'), 1700);
      client.on('message', (message: socket.SocketMessageInfo): void => {
        if (stage !== 'send' && stage !== 'reply') {
          finish('unsolicited');
          return;
        }
        const bytes = new Uint8Array(message.message);
        if (relay) {
          if (message.remoteInfo.port !== PORT || normalized(message.remoteInfo.address) !== remote.address ||
            !relay.received(ipv6) || bytes.length !== ACK.length) {
            finish('invalid');
            return;
          }
        }
        for (let i = 0; i < bytes.length; i++) {
          if (received >= ACK.length || bytes[i] !== ACK[received++]) {
            finish('invalid');
            return;
          }
        }
        if (relay) {
          try {
            verify(running, vpn.netId);
            finish('ack');
          } catch {
            finish('vpn-changed');
          }
        }
      });
      // TCP may fragment the three bytes. Require EOF to reject extra data.
      tcp?.on('close', (): void => {
        if (received === 3) {
          try {
            verify(running, vpn.netId);
            finish('ack');
          } catch {
            finish('vpn-changed');
          }
        } else {
          finish(received ? 'truncated' : 'closed');
        }
      });
      client.on('error', (err: BusinessError): void => finish(failure(stage, err.code)));
      transmit().catch((err: Error): void => {
        finish(err instanceof ProbeFailure ? err.message : failure(stage, (err as BusinessError).code));
      });
    });
  } finally {
    done = true;
    relay?.arm(ipv6, false);
    clearTimeout(timer);
    // The peer may already have closed the socket.
    await client.close().catch((): void => {});
  }
}

export async function send(bundle: string, uid: number, active: () => boolean): Promise<string> {
  const index = CLIENTS.indexOf(bundle);
  if (index < 0 || uid <= 0 || uid !== process.uid || !active()) {
    return '未发送';
  }
  const label = index === 0 ? 'A' : 'B';
  try {
    const vpn = tunnel();
    const relay = new LocalAck();
    let results: string[] = [];
    try {
      await relay.listen(label, vpn.netId, active);
      results = await Promise.all([
        attempt(label, false, vpn, active), attempt(label, true, vpn, active),
        attempt(label, false, vpn, active, relay), attempt(label, true, vpn, active, relay)
      ]);
    } finally {
      await relay.close();
    }
    hilog.info(0, TAG, '%{public}s', label + ' v4 ' + results[0]);
    hilog.info(0, TAG, '%{public}s', label + ' v6 ' + results[1]);
    hilog.info(0, TAG, '%{public}s', label + ' udp4 ' + results[2]);
    hilog.info(0, TAG, '%{public}s', label + ' udp6 ' + results[3]);
    return 'TCP4 ' + results[0] + ' · TCP6 ' + results[1] + '\nUDP4 ' + results[2] + ' · UDP6 ' + results[3];
  } catch (reason) {
    const status = reason instanceof ProbeFailure ? reason.message : 'network-error';
    hilog.warn(0, TAG, '%{public}s', label + ' stopped=' + status);
    return '已停止（' + status + '）';
  }
}
