import { util } from '@kit.ArkTS';
import core from 'libhiddify.so';
import { AUTO_NODE, ProfileStore, SessionProfile } from '../profiles/ProfileStore';
import { COMMAND, STATUS, Signal, notify } from './VpnChannel';
import { Diagnostics } from './Diagnostics';
import { SpeedPlan } from '../profiles/SpeedPlan';

// No node names, profile data or arbitrary native error messages on the event bus.
const LIMIT = 4096;
const PART_SIZE = 12288;
const MAX_PARTS = 32;
const INFO_SIZE = 3200;
const INFO_PARTS = 64;

interface Request {
  id: string;
  op: string;
  index: number;
  detail?: string;
}

interface Part {
  id: string;
  offset: number;
  count: number;
  data: string;
}

interface Result {
  usage?: number[];
  invalid?: number[];
  upgrades?: number[];
  sleeping?: number[];
  excluded?: number[];
  code: number;
  selected: number;
  active: number;
  distributed?: boolean;
  recent?: number;
  delay?: number;
  delays?: number[];
  uploads?: number[];
  downloads?: number[];
  testing?: boolean;
}

interface Pending {
  op: string;
  timer: number;
  parts: Map<number, string>;
  count: number;
  resolve: (value: string) => void;
}

function failure(code: number): Result {
  return { code: code, selected: -1, active: -1, delays: [], uploads: [], downloads: [], testing: false };
}

function validIndex(index: number): boolean {
  return Number.isInteger(index) && index >= -1 && index < LIMIT;
}

function chainCommand(op: string): boolean {
  return ['chainSelect', 'chainStatus', 'chainCardStatus', 'chainTest', 'chainSpeed', 'chainClearSpeed',
    'chainCancel', 'chainRollback'].includes(op);
}

function cardStatus(op: string): boolean {
  return op === 'cardStatus' || op === 'chainCardStatus';
}

function allowed(op: string, index: number): boolean {
  if (op === 'providerSearch' || cardStatus(op)) {
    return index === -1;
  }
  return (chainCommand(op) || ['test', 'speed', 'clearSpeed', 'cancel', 'status', 'select', 'wake'].includes(op)) &&
    validIndex(index);
}

function numbers(values?: number[]): number[] {
  if (!Array.isArray(values) || values.length > LIMIT || !values.every((n: number) => Number.isFinite(n))) {
    return [];
  }
  return values;
}

function parseResult(data: string, op: string): Result {
  const raw = JSON.parse(data) as Result;
  if (!Number.isInteger(raw.code) || !validIndex(raw.selected) || !validIndex(raw.active)) {
    return failure(20);
  }
  const distributed = raw.selected === -1 && raw.distributed === true;
  const recent = raw.recent ?? -1;
  if (cardStatus(op)) {
    const delay = raw.delay ?? 0;
    return {
      code: raw.code, selected: raw.selected, active: distributed ? -1 : raw.active, distributed: distributed,
      recent: distributed && validIndex(recent) ? recent : -1, delay: Number.isSafeInteger(delay) && delay > 0 ? delay : 0
    };
  }
  return {
    code: raw.code, selected: raw.selected, active: distributed ? -1 : raw.active, testing: raw.testing === true,
    distributed: distributed, recent: distributed && validIndex(recent) ? recent : -1,
    delays: numbers(raw.delays), uploads: numbers(raw.uploads), downloads: numbers(raw.downloads),
    usage: numbers(raw.usage ?? []), invalid: numbers(raw.invalid ?? []), upgrades: numbers(raw.upgrades ?? []),
    sleeping: numbers(raw.sleeping ?? []), excluded: numbers(raw.excluded ?? [])
  };
}

// One private, non-sticky event channel, scoped to this bundle and session.
// A fresh ID isolates late responses after a page is recreated.
export class NodeClient {
  private pending: Map<string, Pending> = new Map<string, Pending>();

  request(bundle: string, session: string, op: string, index: number, detail: string = ''): Promise<string> {
    const info = op === 'diagnostic';
    if (!session || (info ? (!detail || detail.length > 2048) : !allowed(op, index))) {
      return Promise.resolve(JSON.stringify(failure(session ? 20 : 19)));
    }
    let duplicate = false;
    this.pending.forEach((entry: Pending) => {
      if (!info && op === entry.op) {
        duplicate = true;
      }
    });
    if (duplicate || this.pending.size >= 12) {
      return Promise.resolve(JSON.stringify(failure(23)));
    }
    const id = util.generateRandomUUID();
    const request: Request = { id: id, op: op, index: index };
    if (info || op === 'speed' || chainCommand(op)) {
      request.detail = detail;
    }
    return new Promise<string>((resolve) => {
      const timeout = info && /"op"\s*:\s*"routeTest"/.test(detail) ? 18000 :
        (op === 'select' || op === 'chainSelect' ? 15000 : 6000);
      const timer = setTimeout(() => this.finish(id, failure(24)), timeout);
      this.pending.set(id, { op: op, timer: timer, parts: new Map<number, string>(), count: 0, resolve: resolve });
      notify(bundle, COMMAND, session, Signal.NodeRequest, JSON.stringify(request));
    });
  }

  receive(detail: string): void {
    try {
      const part = JSON.parse(detail) as Part;
      const entry = this.pending.get(part.id);
      if (!entry || !Number.isInteger(part.count) || !Number.isInteger(part.offset) ||
        part.count < 1 || part.count > (entry.op === 'diagnostic' ? INFO_PARTS : MAX_PARTS) ||
        part.offset < 0 || part.offset >= part.count ||
        typeof part.data !== 'string' || part.data.length > (entry.op === 'diagnostic' ? INFO_SIZE : PART_SIZE) ||
        (entry.count !== 0 && entry.count !== part.count)) {
        return;
      }
      entry.count = part.count;
      entry.parts.set(part.offset, part.data);
      if (entry.parts.size === part.count) {
        let body = '';
        for (let i = 0; i < part.count; i++) {
          body += entry.parts.get(i) ?? '';
        }
        if (entry.op === 'diagnostic') {
          this.pending.delete(part.id);
          clearTimeout(entry.timer);
          entry.resolve(body);
        } else {
          this.finish(part.id, parseResult(body, entry.op));
        }
      }
    } catch {
      // Invalid or incomplete responses are not applied. The deadline still fires.
    }
  }

  close(): void {
    this.pending.forEach((entry: Pending) => {
      clearTimeout(entry.timer);
      entry.resolve(JSON.stringify(failure(22)));
    });
    this.pending.clear();
  }

  private finish(id: string, result: Result): void {
    const entry = this.pending.get(id);
    if (entry) {
      this.pending.delete(id);
      clearTimeout(entry.timer);
      entry.resolve(JSON.stringify(result));
    }
  }
}

async function invoke(op: string, index: number, detail: string = ''): Promise<Result> {
  let speed: SpeedPlan | undefined = undefined;
  if (op === 'speed' || op === 'chainSpeed') {
    if (!detail || detail.length > 4608) {
      return failure(20);
    }
    const parsed = JSON.parse(detail) as SpeedPlan;
    speed = { direction: parsed.direction, size: parsed.size, mask: parsed.mask, fastest: parsed.fastest };
  }
  const task: Promise<string> = core.command(JSON.stringify({ op: op, index: index, speed: speed }));
  return parseResult(await task, op);
}

// Owned by one running extension. Only the store ID and node ordering are
// retained; never retain a second copy of the subscription body.
export class SessionNodes {
  private readonly diagnostics: Diagnostics = new Diagnostics();
  private readonly hidden: boolean;
  private readonly store: ProfileStore;
  private readonly profileId: string;
  private readonly nodes: string[];
  private readonly chainCount: number;
  private readonly chainRevision: string;
  private readonly failed: () => void;
  private closed: boolean = false;
  private switching: boolean = false;

  constructor(store: ProfileStore, profile: SessionProfile, failed: () => void) {
    this.store = store;
    this.hidden = !!profile.protectedConfig;
    this.profileId = profile.id;
    this.nodes = profile.nodes;
    this.chainCount = profile.chainCount ?? 0;
    this.chainRevision = String(profile.chainRevision ?? 0);
    this.failed = failed;
  }

  close(): void {
    this.closed = true;
  }

  async execute(bundle: string, session: string, detail: string): Promise<void> {
    if (this.closed) {
      return;
    }
    let request: Request;
    try {
      request = JSON.parse(detail) as Request;
      if (typeof request.id !== 'string' || !/^[0-9a-fA-F-]{36}$/.test(request.id)) {
        return;
      }
    } catch {
      return;
    }
    const info = request.op === 'diagnostic';
    let body: string;
    try {
      body = info ? await this.diagnostics.execute(request.detail ?? '', this.nodes.length, this.hidden, this.chainCount, this.chainRevision) :
        JSON.stringify(await this.dispatch(request.op, request.index, request.detail));
    } catch {
      body = JSON.stringify(failure(20));
    }
    if (this.closed) {
      return;
    }
    // The complete 4096-node timing and bandwidth tables exceed a single
    // common event. Bound each independently and tolerate out-of-order delivery.
    const size = info ? INFO_SIZE : PART_SIZE;
    if (body.length > size * (info ? INFO_PARTS : MAX_PARTS)) {
      body = JSON.stringify(failure(18));
    }
    const count = Math.ceil(body.length / size);
    for (let offset = 0; offset < count; offset++) {
      const part: Part = {
        id: request.id, offset: offset, count: count,
        data: body.slice(offset * size, (offset + 1) * size)
      };
      notify(bundle, STATUS, session, Signal.NodeResult, JSON.stringify(part));
    }
  }

  // The local proxy lives in this process. Keep its selection transaction,
  // protected-data checks and diagnostics identical to the extension's.
  async local(op: string, index: number, detail: string): Promise<string> {
    if (this.closed) {
      return JSON.stringify(failure(19));
    }
    try {
      if (op === 'diagnostic') {
        return await this.diagnostics.execute(detail, this.nodes.length, this.hidden, this.chainCount, this.chainRevision);
      }
      return JSON.stringify(await this.dispatch(op, index, detail));
    } catch {
      return JSON.stringify(failure(20));
    }
  }

  private async dispatch(op: string, index: number, detail: string = ''): Promise<Result> {
    const chain = chainCommand(op);
    if (this.closed || !allowed(op, index) || index >= (chain ? this.chainCount : this.nodes.length)) {
      return failure(20);
    }
    if (op === 'chainSpeed') {
      // A stale sheet must never run a transfer against another subscription.
      const prefix = this.chainRevision + ':';
      if (!this.chainCount || !detail.startsWith(prefix)) {
        return failure(26);
      }
      detail = detail.slice(prefix.length);
    } else if (chain && (!this.chainCount || detail !== this.chainRevision)) {
      return failure(26);
    }
    if (this.switching && op !== 'cancel') {
      return failure(23);
    }
    if (op === 'chainSelect' || op === 'chainRollback') {
      this.switching = true;
      try {
        return await invoke(op, index);
      } finally {
        this.switching = false;
      }
    }
    if (op !== 'select') {
      return invoke(op, index, detail);
    }
    this.switching = true;
    try {
      const result = await invoke('select', index);
      if (this.closed || result.code !== 0) {
        return result;
      }
      try {
        if (result.selected !== index) {
          throw new Error('Selection mismatch');
        }
        await this.store.select(this.profileId, index === -1 ? AUTO_NODE : this.nodes[index]);
      } catch {
        if (!this.closed) {
          await this.rollback();
        }
        return failure(25);
      }
      return result;
    } finally {
      this.switching = false;
    }
  }

  private async rollback(): Promise<void> {
    try {
      const restored = await invoke('rollback', -1);
      if (restored.code === 0) {
        return;
      }
    } catch {
      // Refuse to keep a live route that disagrees with the saved selection.
    }
    if (!this.closed) {
      this.failed();
    }
  }
}
