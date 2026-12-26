import { socket, connection } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';

// Wire format of hiddify-app v6.2.1, profile/add/phone_import/{send_to_tv,phone_import_server}.dart.
const MAX_TEXT = 64 * 1024;

export interface TelevisionTarget {
  authority: string;
  address: string;
  family: number;
  port: number;
  code: string;
}

export enum TransferResult {
  Sent,
  InvalidAddress,
  InvalidLink,
  TooLarge,
  Busy,
  Expired,
  NoNetwork,
  Unreachable,
  Cancelled
}

function localV4(a: number, b: number): boolean {
  return a === 10 || a === 127 || (a === 172 && b >= 16 && b <= 31) ||
    (a === 192 && b === 168) || (a === 169 && b === 254);
}

function octets(host: string): number[] {
  const parts = host.split('.');
  if (parts.length !== 4 || !parts.every((s: string): boolean =>
    /^(0|[1-9][0-9]{0,2})$/.test(s) && Number(s) <= 255)) {
    return [];
  }
  return parts.map((s: string): number => Number(s));
}

function localV6(host: string): boolean {
  let text = host;
  if (host.includes('.')) {
    const split = host.lastIndexOf(':') + 1;
    const ip = octets(host.substring(split));
    if (!split || !ip.length) {
      return false;
    }
    text = host.substring(0, split) + (ip[0] * 256 + ip[1]).toString(16) + ':' +
      (ip[2] * 256 + ip[3]).toString(16);
  }
  const sides = text.split('::');
  if (sides.length > 2) {
    return false;
  }
  const left = sides[0] ? sides[0].split(':') : [];
  const right = sides[1] ? sides[1].split(':') : [];
  const missing = 8 - left.length - right.length;
  if ((sides.length === 1 && missing !== 0) || (sides.length === 2 && missing <= 0)) {
    return false;
  }
  const fields = left.concat(new Array<string>(missing).fill('0'), right);
  if (!fields.every((s: string): boolean => /^[a-f0-9]{1,4}$/.test(s))) {
    return false;
  }
  const groups = fields.map((s: string): number => Number.parseInt(s, 16));
  if (groups[0] >= 0xfc00 && groups[0] <= 0xfdff || groups[0] >= 0xfe80 && groups[0] <= 0xfebf) {
    return true;
  }
  if (!groups.slice(0, 5).every((g: number): boolean => g === 0)) {
    return false;
  }
  if (groups[5] === 0xffff) {
    return localV4(groups[6] >> 8, groups[6] & 255);
  }
  return groups[5] === 0 && groups[6] === 0 && groups[7] === 1;
}

// Parse the address literally, before any URL normalization. No hostnames,
// integer/short IPv4 forms, userinfo, URL parameters or encoded path segments.
export function televisionTarget(value: string): TelevisionTarget | undefined {
  if (value.length > 128) {
    return undefined;
  }
  const match = /^(?:http:\/\/)?(\[[a-f0-9:.]+\]|[0-9.]+):([1-9][0-9]{0,4})\/([0-9]{6})$/i.exec(value.trim());
  if (!match || Number(match[2]) > 65535) {
    return undefined;
  }
  const host = match[1].toLowerCase();
  const v6 = host.startsWith('[');
  const address = v6 ? host.slice(1, -1) : host;
  if (v6) {
    if (!localV6(address)) {
      return undefined;
    }
  } else {
    const ip = octets(address);
    if (!ip.length || !localV4(ip[0], ip[1])) {
      return undefined;
    }
  }
  return { authority: host + ':' + match[2], address: address, family: v6 ? 2 : 1,
    port: Number(match[2]), code: match[3] };
}

async function localNetwork(): Promise<connection.NetHandle | undefined> {
  let networks: connection.NetHandle[];
  try {
    networks = await connection.getAllNets();
  } catch {
    return undefined;
  }
  for (const net of networks) {
    try {
      const types = (await connection.getNetCapabilities(net)).bearerTypes;
      if (!types.includes(connection.NetBearType.BEARER_VPN) &&
        (types.includes(connection.NetBearType.BEARER_WIFI) || types.includes(connection.NetBearType.BEARER_ETHERNET))) {
        return net;
      }
    } catch {
      // A network can disappear while reading the list.
    }
  }
  return undefined;
}

function status(code: number): TransferResult {
  switch (code) {
    case 200:
    case 303: return TransferResult.Sent;
    case 404: return TransferResult.Expired;
    case 413: return TransferResult.TooLarge;
    case 429: return TransferResult.Busy;
    default: return TransferResult.Unreachable;
  }
}

// One local HTTP/1.1 form POST. Pin its socket to a physical LAN, never a
// proxy. The receiver's 303 is the acknowledgement. Do not follow Location.
export class TvTransfer {
  private client?: socket.TCPSocket;
  private finish?: (result: TransferResult) => void;
  private timer: number = -1;
  private line: string = '';
  private used: boolean = false;

  send(value: string, source: string): Promise<TransferResult> {
    if (this.used) {
      return Promise.resolve(TransferResult.Cancelled);
    }
    this.used = true;
    const target = televisionTarget(value);
    if (!target) {
      return Promise.resolve(TransferResult.InvalidAddress);
    }
    if (source.length > MAX_TEXT || util.TextEncoder.create('utf-8').encodeInto(source).byteLength > MAX_TEXT) {
      return Promise.resolve(TransferResult.TooLarge);
    }
    if (!/^https?:\/\/[^/?#\s]+[^\s]*$/i.test(source) || /[\x00-\x1f\x7f]/.test(source)) {
      return Promise.resolve(TransferResult.InvalidLink);
    }
    let body: string;
    try {
      body = 'link=' + encodeURIComponent(source);
    } catch {
      return Promise.resolve(TransferResult.InvalidLink);
    }
    if (body.length > 3 * MAX_TEXT) {
      return Promise.resolve(TransferResult.TooLarge);
    }
    return new Promise<TransferResult>((resolve: (result: TransferResult) => void): void => {
      this.finish = resolve;
      this.timer = setTimeout((): void => this.end(TransferResult.Unreachable), 10000);
      this.post(target, body);
    });
  }

  cancel(): void {
    this.used = true;
    this.end(TransferResult.Cancelled);
  }

  private async post(target: TelevisionTarget, body: string): Promise<void> {
    const network = await localNetwork();
    if (!network || !this.finish) {
      this.end(TransferResult.NoNetwork);
      return;
    }
    try {
      const client = socket.constructTCPSocketInstance();
      this.client = client;
      client.on('error', (): void => this.end(TransferResult.Unreachable));
      client.on('close', (): void => this.end(TransferResult.Unreachable));
      await client.bind({ address: target.family === 2 ? '::' : '0.0.0.0', family: target.family, port: 0 });
      if (!this.finish) {
        this.close(client);
        return;
      }
      await network.bindSocket(client);
      if (!this.finish) {
        return;
      }
      await client.connect({ address: { address: target.address, family: target.family, port: target.port },
        timeout: 8000 });
      if (!this.finish) {
        return;
      }
      client.on('message', (event: socket.SocketMessageInfo): void => this.read(event.message));
      const request = 'POST /' + target.code + ' HTTP/1.1\r\nHost: ' + target.authority +
        '\r\nContent-Type: application/x-www-form-urlencoded; charset=utf-8\r\nContent-Length: ' + body.length +
        '\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n' + body;
      await client.send({ data: request });
    } catch {
      this.end(TransferResult.Unreachable);
    }
  }

  private read(buffer: ArrayBuffer): void {
    // Only the status line is needed. Never store the page or a remote error.
    for (const byte of new Uint8Array(buffer)) {
      if (byte === 10) {
        const match = /^HTTP\/1\.[01] ([0-9]{3})(?: |$)/.exec(this.line.trimEnd());
        this.end(match ? status(Number(match[1])) : TransferResult.Unreachable);
        return;
      }
      if (this.line.length >= 256) {
        this.end(TransferResult.Unreachable);
        return;
      }
      this.line += String.fromCharCode(byte);
    }
  }

  private end(result: TransferResult): void {
    const done = this.finish;
    this.finish = undefined;
    if (done) {
      clearTimeout(this.timer);
      if (this.client) {
        this.close(this.client);
        this.client = undefined;
      }
      done(result);
    }
  }

  private close(client: socket.TCPSocket): void {
    try {
      client.close().catch((): void => {});
    } catch {
      // Cancellation and a remote close may coincide.
    }
  }
}
