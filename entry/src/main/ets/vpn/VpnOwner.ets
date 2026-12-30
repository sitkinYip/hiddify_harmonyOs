import { appManager } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { socket } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

function pathFor(filesDir: string, session: string): string {
  return filesDir + '/vpn-' + session + '.sock';
}

function unlink(path: string): void {
  try {
    if (fs.accessSync(path)) {
      fs.unlinkSync(path);
    }
  } catch {
    // The server may have already unlinked the socket on close.
  }
}

// Kept by the UI process, independently of the lifetime of the ArkUI page.
// The socket is a lifetime signal only. No profile data is exchanged.
class Owner {
  session: string;
  path: string;
  server?: socket.LocalSocketServer;
  peer?: socket.LocalSocketConnection;

  constructor(filesDir: string, session: string) {
    this.session = session;
    this.path = pathFor(filesDir, session);
  }

  async listen(onLost: () => void): Promise<void> {
    try {
      this.server = socket.constructLocalSocketServerInstance();
      this.server.on('connect', (peer: socket.LocalSocketConnection) => {
        if (owner === this && !this.peer) {
          this.peer = peer;
          try {
            peer.on('close', (): void => {
              if (owner === this && this.peer === peer) {
                onLost();
              }
            });
          } catch {
            hilog.warn(0, 'Hiddify', 'VPN peer monitor unavailable');
          }
        } else {
          peer.close().catch(() => {});
        }
      });
      await this.server.listen({ address: this.path });
    } catch {
      hilog.warn(0, 'Hiddify', 'Local owner socket unavailable, checking UI process');
    }
  }

  async close(): Promise<void> {
    try {
      await this.peer?.close();
    } catch {
      // The VPN process may already have released its end.
    }
    try {
      await this.server?.close();
    } catch {
      // Includes a server whose listen call failed.
    }
    unlink(this.path);
  }
}

let owner: Owner | undefined = undefined;

export function ownsVpnSession(session: string): boolean {
  return owner?.session === session;
}

export async function holdOwner(filesDir: string, session: string, onLost: () => void): Promise<void> {
  releaseOwner();
  const instance = new Owner(filesDir, session);
  owner = instance;
  await instance.listen(onLost);
  if (instance !== owner) {
    instance.close();
  }
}

export function releaseOwner(session?: string): void {
  if (owner && (!session || owner.session === session)) {
    const instance = owner;
    owner = undefined;
    instance.close();
  }
}

// A killed UI cannot run an exit hook. Kernel peer closure still works when a
// living UI is suspended. Only trust process-list absence after observing the
// owner in the calling application's process list on this device.
export class OwnerWatch {
  private peer?: socket.LocalSocket;
  private timer: number = -1;
  private ended: boolean = false;
  private path: string = '';

  async start(filesDir: string, session: string, pid: number, onExit: () => void): Promise<boolean> {
    this.path = pathFor(filesDir, session);
    let linked = false;
    try {
      const peer = socket.constructLocalSocketInstance();
      this.peer = peer;
      peer.on('close', () => {
        if (linked && !this.ended) {
          onExit();
        }
      });
      await peer.connect({ address: { address: this.path }, timeout: 2000 });
      linked = true;
    } catch {
      hilog.warn(0, 'Hiddify', 'VPN owner socket unavailable');
    }
    const visible = await this.present(pid);
    if (visible === true) {
      this.observe(pid, onExit);
    }
    return linked || visible === true;
  }

  private async present(pid: number): Promise<boolean | undefined> {
    try {
      const list = await appManager.getRunningProcessInformation();
      return list.some((item) => item.pid === pid);
    } catch {
      return undefined;
    }
  }

  private observe(pid: number, onExit: () => void, misses: number = 0): void {
    this.timer = setTimeout(async () => {
      const running = await this.present(pid);
      if (this.ended) {
        return;
      }
      if (running === false && misses > 0) {
        onExit();
      } else {
        this.observe(pid, onExit, running === false ? misses + 1 : 0);
      }
    }, 2000);
  }

  close(): void {
    this.ended = true;
    clearTimeout(this.timer);
    this.peer?.close().catch(() => {});
    if (this.path) {
      unlink(this.path);
    }
  }
}
