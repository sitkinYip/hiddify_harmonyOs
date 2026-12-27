import { connection } from '@kit.NetworkKit';
import core from 'libhiddify.so';

const ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789';

// Each invocation draws fresh, uniformly distributed characters from Go
// crypto/rand. Never read the saved installation ID or a previous password.
export async function proxyPassword(): Promise<string> {
  const task: Promise<string> = core.seed();
  const random = await task;
  if (/^[a-zA-Z0-9]{24}$/.test(random)) {
    let text = '';
    for (let i = 0; i < random.length; i++) {
      if (ALPHABET.includes(random.charAt(i))) {
        text += random.charAt(i);
      }
      if (text.length === 8) {
        return text.slice(0, 4) + '-' + text.slice(4);
      }
    }
  }
  throw new Error('无法生成代理密码');
}

export function proxyLink(host: string, port: number, password: string, telegram: boolean = false): string {
  if (!host) {
    return '';
  }
  const secret = encodeURIComponent(password);
  if (telegram) {
    return 'tg://socks?server=' + encodeURIComponent(host) + '&port=' + port +
      (password ? '&user=hiddify&pass=' + secret : '');
  }
  const address = host.includes(':') ? '[' + host + ']' : host;
  return 'socks://' + (password ? 'hiddify:' + secret + '@' : '') + address + ':' + port +
    (host === '127.0.0.1' ? '#Localhost only' : '#LAN only');
}

export async function sharingAddress(): Promise<string> {
  let networks: connection.NetHandle[];
  try {
    networks = await connection.getAllNets();
  } catch {
    return '';
  }
  let fallback = '';
  for (const net of networks) {
    try {
      const types = (await connection.getNetCapabilities(net)).bearerTypes;
      if (types.includes(connection.NetBearType.BEARER_VPN) ||
        (!types.includes(connection.NetBearType.BEARER_WIFI) && !types.includes(connection.NetBearType.BEARER_ETHERNET))) {
        continue;
      }
      const properties = await connection.getConnectionProperties(net);
      for (const link of properties.linkAddresses) {
        const host = link.address.address;
        if (/^(?:192\.168\.|10\.|172\.(?:1[6-9]|2\d|3[01])\.)/.test(host)) {
          return host;
        }
        if (/^f[cd][a-f0-9:]+$/i.test(host)) {
          fallback = host;
        }
      }
    } catch {
      // A physical network may go away after enumeration.
    }
  }
  return fallback;
}
