// The VPN extension owns the connections. Neither snapshots nor searches
// belong in the profile database, a log, or process-wide application storage.
export const CONNECTION_PAGE_SIZE: number = 60;

export interface ConnectionItem {
  id: string;
  network: string;
  inbound: string;
  inboundType: string;
  source: string;
  destination: string;
  original?: string;
  host: string;
  protocol: string;
  rule: string;
  process: string;
  chain: string[];
  startedAt: number;
  upload: number;
  download: number;
  uploadSpeed: number;
  downloadSpeed: number;
}

export interface ConnectionPage {
  items: ConnectionItem[];
  total: number;
  matched: number;
  uploadTotal: number;
  downloadTotal: number;
}

interface ConnectionResult {
  code: number;
  connections?: ConnectionPage;
}

interface ConnectionRequest {
  op: string;
  query?: string;
  offset?: number;
  limit?: number;
  id?: string;
  owners?: boolean;
}

export interface FeedState {
  status: string;
  query: string;
  offset: number;
  closing: string;
  page?: ConnectionPage;
}

export function idleFeed(): FeedState {
  return { status: 'idle', query: '', offset: 0, closing: '' };
}

export function chainLabel(chain: string[], names: string[], fixed: string = ''): string {
  return chain.map((key: string): string => {
    if (/^node:\d+$/.test(key)) {
      const index = Number(key.slice(5));
      return names[index] || '节点 ' + (index + 1);
    }
    switch (key) {
      case 'proxy': return '代理';
      case 'auto': return '自动选择';
      case 'direct': return '直连';
      case 'block': return '拦截';
      case 'warp': return 'WARP';
      case 'psiphon': return 'Psiphon';
      case 'chain': return fixed || '固定节点';
      default: return key.split('§')[0].trim();
    }
  }).filter((label: string): boolean => !!label).join(' → ');
}

export function connectionProgram(value: string): string {
  const names = value.split(/[\\/]/).filter((name: string): boolean => !!name);
  return names.length ? names[names.length - 1] : '';
}

export function connectionTime(startedAt: number): string {
  const date = new Date(startedAt);
  if (startedAt <= 0 || !Number.isFinite(date.getTime())) {
    return '';
  }
  return [date.getHours(), date.getMinutes(), date.getSeconds()]
    .map((part: number): string => part.toString().padStart(2, '0')).join(':');
}

function counter(value: number): boolean {
  return Number.isFinite(value) && value >= 0;
}

function validItem(item: ConnectionItem): boolean {
  return !!item && typeof item.id === 'string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(item.id) &&
    (item.original === undefined || typeof item.original === 'string') &&
    Array.isArray(item.chain) && item.chain.every((tag: string) => typeof tag === 'string') &&
    [item.network, item.inbound, item.inboundType, item.source, item.destination, item.host, item.protocol, item.rule,
      item.process].every((value: string): boolean => typeof value === 'string') &&
    [item.startedAt, item.upload, item.download, item.uploadSpeed, item.downloadSpeed].every(counter);
}

function responsePage(raw: string): ConnectionPage {
  const result = JSON.parse(raw) as ConnectionResult;
  const page = result.connections;
  if (result.code !== 0 || !page || !Array.isArray(page.items) || page.items.length > CONNECTION_PAGE_SIZE ||
    !Number.isSafeInteger(page.matched) || !Number.isSafeInteger(page.total) || page.total < page.matched ||
    page.matched < page.items.length || !counter(page.uploadTotal) || !counter(page.downloadTotal) ||
    !page.items.every(validItem) || new Set<string>(page.items.map((item: ConnectionItem) => item.id)).size !==
    page.items.length) {
    throw new Error('无效的连接列表');
  }
  return page;
}

// One poll at a time. A late poll cannot restore a closed connection or a
// previous filter, and a delayed confirmation cannot close a newer tunnel.
export class ConnectionFeed {
  private active: boolean = false;
  private revision: number = 0;
  private reading: boolean = false;
  private waiting: boolean = false;
  private timer: number = -1;
  private backoff: number = 2000;
  private query: string = '';
  private offset: number = 0;
  private owners: boolean = false;
  private positions: number[] = [];
  private closing: string = '';
  private snapshot?: ConnectionPage;
  private readonly request: (raw: string) => Promise<string>;
  private readonly show: (state: FeedState) => void;
  private readonly failed: () => void;

  constructor(request: (raw: string) => Promise<string>, show: (state: FeedState) => void, failed: () => void) {
    this.request = request;
    this.show = show;
    this.failed = failed;
  }

  private publish(status: string): void {
    this.show({ status: status, query: this.query, offset: this.offset, closing: this.closing, page: this.snapshot });
  }

  private invalidate(): void {
    this.revision++;
    clearTimeout(this.timer);
    this.waiting = false;
    this.backoff = 2000;
    this.snapshot = undefined;
  }

  setActive(active: boolean): void {
    if (this.active === active) {
      return;
    }
    this.active = active;
    this.closing = '';
    this.offset = 0;
    this.positions = [];
    this.invalidate();
    this.publish(active ? 'loading' : 'idle');
    if (active) {
      this.read();
    }
  }

  setOwners(owners: boolean): void {
    if (this.owners === owners) {
      return;
    }
    this.owners = owners;
    this.positions = [];
    this.offset = 0;
    if (this.active && !this.closing) {
      this.invalidate();
      this.publish('loading');
      this.read();
    }
  }

  private schedule(delay: number): void {
    clearTimeout(this.timer);
    this.timer = setTimeout((): void => {
      this.read();
    }, delay);
  }

  private async read(): Promise<void> {
    if (!this.active || this.closing) {
      return;
    }
    if (this.reading) {
      this.waiting = true;
      return;
    }
    this.reading = true;
    const revision = this.revision;
    try {
      const query: ConnectionRequest = {
        op: 'connections', query: this.query, offset: this.offset, limit: CONNECTION_PAGE_SIZE, owners: this.owners
      };
      const raw = await this.request(JSON.stringify(query));
      if (!this.active || revision !== this.revision) {
        return;
      }
      const page = responsePage(raw);
      this.backoff = 2000;
      // Connections can finish while a later page is on screen.
      if (this.offset && this.offset >= page.matched) {
        do {
          this.offset = this.positions.pop() ?? 0;
        } while (this.offset > 0 && this.offset >= page.matched);
        this.waiting = true;
        return;
      }
      if (page.matched > this.offset && !page.items.length) {
        throw new Error('读取连接列表失败');
      }
      if (!this.owners) {
        for (const item of page.items) {
          item.process = '';
        }
      }
      this.snapshot = page;
      this.publish('ready');
      this.schedule(1000);
    } catch {
      if (this.active && revision === this.revision) {
        this.snapshot = undefined;
        this.publish('error');
        this.schedule(this.backoff);
        this.backoff = Math.min(30000, this.backoff * 2);
      }
    } finally {
      this.reading = false;
      if (this.waiting && this.active) {
        this.waiting = false;
        this.schedule(0);
      }
    }
  }

  search(value: string): void {
    const next = value.trim().slice(0, 256);
    if (next === this.query) {
      return;
    }
    this.query = next;
    this.offset = 0;
    this.positions = [];
    if (!this.active || this.closing) {
      return;
    }
    this.invalidate();
    this.publish('loading');
    this.schedule(200);
  }

  move(direction: number): void {
    if (!this.active || this.closing) {
      return;
    }
    if (direction > 0) {
      // An IPC byte budget can truncate a page before the nominal row
      // limit. Advance by the actual count, never skip undisplayed rows.
      if (!this.snapshot || this.offset + this.snapshot.items.length >= this.snapshot.matched) {
        return;
      }
      this.positions.push(this.offset);
      this.offset += this.snapshot.items.length;
    } else if (direction < 0) {
      if (!this.positions.length) {
        return;
      }
      this.offset = this.positions.pop() ?? 0;
    }
    this.invalidate();
    this.publish('loading');
    this.read();
  }

  closeAllAction(): () => void {
    const revision = this.revision;
    return (): void => {
      if (this.revision === revision) {
        this.close('all');
      }
    };
  }

  async close(id: string): Promise<void> {
    if (!this.active || this.closing || !this.snapshot || !this.snapshot.total ||
      (id !== 'all' && !this.snapshot.items.some((item: ConnectionItem): boolean => item.id === id))) {
      return;
    }
    clearTimeout(this.timer);
    this.waiting = false;
    this.closing = id;
    const revision = ++this.revision;
    this.publish('ready');
    try {
      const query: ConnectionRequest = { op: 'closeConnection', id: id };
      const result = JSON.parse(await this.request(JSON.stringify(query))) as ConnectionResult;
      if (revision === this.revision && result.code !== 0) {
        this.failed();
      }
    } catch {
      if (revision === this.revision) {
        this.failed();
      }
    } finally {
      if (revision === this.revision) {
        this.closing = '';
        this.read();
      }
    }
  }
}
