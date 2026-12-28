import { common } from '@kit.AbilityKit';
import core from 'libhiddify.so';
import { AUTO_NODE, Measurements, noMeasurements, ProfileStore, VpnProfile } from './ProfileStore';
import { AppSettings, chainProvider } from '../settings/SettingsStore';
import { VpnController } from '../vpn/VpnController';
import { SpeedPlan } from './SpeedPlan';

export interface NodeView {
  freshDelays?: number[];
  usage?: number[];
  invalid?: number[];
  upgrades?: number[];
  freshDownloads?: number[];
  freshUploads?: number[];
  values: Measurements;
  sleeping?: number[];
  excluded?: number[];
  active: number;
  distributed?: boolean;
  recent?: number;
  testing: boolean;
}

export function idleView(values: Measurements = noMeasurements()): NodeView {
  return { values: values, active: -1, testing: false };
}

interface Request {
  speed?: SpeedPlan;
  op: string;
  index: number;
  content?: string;
  dir?: string;
  settings?: string;
}

interface Reply extends Measurements {
  usage?: number[];
  invalid?: number[];
  upgrades?: number[];
  code: number;
  sleeping?: number[];
  excluded?: number[];
  testing: boolean;
  distributed?: boolean;
  recent?: number;
  active: number;
  selected: number;
}

export function mergeValues(current: number[], stable: number[]): number[] {
  return current.map((n: number, i: number): number => n || stable[i] || 0);
}

function failure(code: number, op: string = ''): string {
  switch (code) {
    case 14: return '节点已失效，请更新订阅';
    case 18: return '单份配置最多支持 4096 个节点';
    case 19: return 'VPN 已断开';
    case 20: return '请检查网络设置';
    case 21: return op === 'select' ? '新节点不可用，已保留原节点' : '代理尚未就绪，请稍后重试';
    case 22: return '操作已取消';
    case 23: return '正在测速，请稍后重试';
    case 24: return '未及时收到节点状态，请稍后确认';
    case 25: return '节点选择未保存，已恢复原节点';
    case 26: return '链式代理设置无效，请检查节点和地区';
    case 27: return '两跳不能使用同一节点，请更换主节点';
    case 28: return '请在链式代理设置中确认服务商授权';
    case 29: return '当前链路不支持此操作';
    case 31: return '没有符合地区限制的节点，请调整自动选择地区或手选节点';
    default: return '节点操作失败，请重试';
  }
}

// The UI and the VPN extension each own a core. Only the extension may
// select a live member. Never send profile data across the event channel.
export class NodeSession {
  private store: ProfileStore;
  private controller: VpnController;
  private dir: string;
  private profile?: VpnProfile;
  private update: (view: NodeView, selection: string) => void;
  private onError: (message: string) => void;
  private view: NodeView = idleView();
  private stable: Measurements = noMeasurements();
  private route: string = '';
  private routeChanged: boolean = false;
  private online: boolean = false;
  private visible: boolean = true;
  private expanded: boolean = false;
  private timer: number = -1;
  private epoch: number = 0;
  private revision: number = 0;
  private loading: boolean = false;
  private busy: boolean = false;
  private regionBlocked: boolean = false;
  private last: string = '';
  private excluded: number[] = [];

  constructor(context: common.Context, store: ProfileStore, controller: VpnController,
    update: (view: NodeView, selection: string) => void, onError: (message: string) => void) {
    this.store = store;
    this.controller = controller;
    this.dir = context.filesDir;
    this.update = update;
    this.onError = onError;
  }

  async reset(profile?: VpnProfile, route?: string): Promise<void> {
    const revision = ++this.revision;
    this.loading = true;
    this.profile = profile;
    this.excluded = [];
    this.route = '';
    this.routeChanged = false;
    this.stable = noMeasurements();
    await this.cancelOffline();
    if (revision !== this.revision) {
      return;
    }
    const saved = profile ? (route ?? await this.store.measurementKey()) : '';
    const key = this.online ? this.controller.activeRoute() : saved;
    const cache = profile && key ? await this.store.measurements(profile.id, profile.updatedAt, key) : noMeasurements();
    const excluded = profile?.keepTop ? await this.store.keepExcluded(profile).catch((): number[] => []) : [];
    if (revision === this.revision) {
      this.excluded = excluded;
      this.loading = false;
      this.route = this.online ? this.controller.activeRoute() : saved;
      this.routeChanged = this.online && (!this.route || this.route !== saved);
      this.stable = this.route === key ? cache : noMeasurements();
      this.view = idleView(this.stable);
      this.view.excluded = this.excluded;
      this.update(this.view, '');
      this.schedule(0);
    }
  }

  async settingsChanged(config: AppSettings): Promise<void> {
    const revision = this.revision;
    const key = await this.store.measurementKey(config);
    if (revision !== this.revision || !this.profile) {
      return;
    }
    // Saving settings leaves a running extension on its original route.
    // Its final samples still belong to that route until disconnection.
    this.routeChanged = !key || key !== this.route;
    if (this.routeChanged && !this.online) {
      await this.reset(this.profile, key);
    }
  }

  connect(online: boolean): void {
    if (this.online === online) {
      return;
    }
    this.online = online;
    if (online) {
      // The settings page may have changed since this extension was
      // started. A reattached page must use the extension's route.
      const active = this.controller.activeRoute();
      if (!active || active !== this.route) {
        this.route = active;
        this.routeChanged = true;
        this.stable = noMeasurements();
      }
    }
    if (!online && this.routeChanged) {
      this.reset(this.profile);
      return;
    }
    this.invalidate();
    this.schedule(0);
  }

  private invalidate(): void {
    clearTimeout(this.timer);
    this.epoch++;
    this.busy = false;
    this.regionBlocked = false;
    this.last = '';
    this.view = idleView(this.stable);
    this.view.excluded = this.excluded;
    this.update(this.view, '');
  }

  async cancelOffline(): Promise<void> {
    const cancel = !this.online && (this.view.testing || this.busy);
    this.invalidate();
    if (cancel) {
      try {
        const task: Promise<string> = core.command('{"op":"cancel","index":-1}');
        await task;
      } catch {
        // The offline engine may already have completed.
      }
    }
  }

  display(visible: boolean, expanded: boolean): void {
    this.visible = visible;
    this.expanded = expanded;
    this.schedule(0);
  }

  private schedule(after: number = -1): void {
    clearTimeout(this.timer);
    if (!this.visible || !this.profile || (!this.online && !this.view.testing) || this.busy || this.loading) {
      return;
    }
    const interval = this.view.testing ? 650 : (this.expanded || this.view.distributed ? 2500 : 10000);
    this.timer = setTimeout(() => this.poll(), after >= 0 ? after : interval);
  }

  private async poll(): Promise<void> {
    const generation = this.epoch;
    try {
      const raw = await this.request('status', -1);
      if (generation === this.epoch && this.profile) {
        this.receive(raw, this.profile);
      }
    } catch (reason) {
      // The next poll reconciles a dropped/late reply after a network handoff.
      if (generation === this.epoch && !this.online) {
        this.invalidate();
        const message = (reason as Error).message;
        const known = [14, 20, 26, 27, 28, 29, 31].some((code: number) => failure(code) === message);
        this.onError(known ? message : '测速失败，请检查配置后重试');
      }
    }
    if (generation === this.epoch) {
      this.schedule();
    }
  }

  private async request(op: string, index: number, config?: AppSettings, plan?: SpeedPlan): Promise<string> {
    if (this.online) {
      return plan ? this.controller.nodeCommand(op, index, JSON.stringify(plan)) : this.controller.nodeCommand(op, index);
    }
    const query: Request = { op: op, index: index, speed: plan };
    if (op === 'test' || op === 'speed') {
      const generation = this.epoch;
      if (!config) {
        throw new Error(failure(20));
      }
      const key = await this.store.measurementKey(config);
      const active = await this.store.active();
      if (generation !== this.epoch || active.id !== this.profile?.id ||
        (active.updatedAt !== undefined && active.updatedAt !== this.profile.updatedAt)) {
        throw new Error(failure(22));
      }
      query.content = active.content;
      query.dir = this.dir;
      if (!key || key !== this.route) {
        this.route = key;
        this.stable = noMeasurements();
        this.last = '';
        this.view = idleView();
        this.update(this.view, '');
      }
      try {
        query.settings = await this.store.nativeSettings(active, config);
      } catch {
        throw new Error(failure(26));
      }
      if (generation !== this.epoch) {
        throw new Error(failure(22));
      }
    }
    return core.command(JSON.stringify(query));
  }

  private receive(raw: string, profile: VpnProfile, op: string = 'status'): void {
    if (op === 'status' && raw === this.last) {
      return;
    }
    const result = JSON.parse(raw) as Reply;
    // A region block is a completed scan with measurements. An explicit
    // selection returning the same code still failed and must reject.
    const blocked = this.online && op === 'status' && result.code === 31;
    if (result.code !== 0 && !blocked) {
      throw new Error(failure(result.code, op));
    }
    const count = profile.nodes.length;
    // The first offline batch parses the profile on a Go worker. Its
    // acknowledgement precedes the allocation of per-node results.
    if (!this.online && result.delays?.length === 0) {
      this.last = raw;
      this.view = { values: this.stable, active: -1, testing: result.testing, excluded: this.excluded };
      this.update(this.view, '');
      return;
    }
    if (result.delays?.length !== count || result.downloads?.length !== count || result.uploads?.length !== count) {
      throw new Error(failure(14));
    }
    const reportBlock = blocked && !this.regionBlocked;
    // While retesting, the core retains its previous member for ranking.
    // Wait for a successful selection or a settled status before showing it.
    if (blocked || op === 'select' || (op === 'status' && (!result.testing || result.selected >= 0))) {
      this.regionBlocked = blocked;
    }
    this.last = raw;
    const data: Measurements = {
      delays: mergeValues(result.delays, this.stable.delays),
      uploads: mergeValues(result.uploads, this.stable.uploads),
      downloads: mergeValues(result.downloads, this.stable.downloads)
    };
    const serving = this.online && !this.regionBlocked;
    const distributed = serving && result.selected === -1 && result.distributed === true;
    const recent = result.recent ?? -1;
    this.view = { values: data, active: serving && !distributed ? result.active : -1,
      usage: result.usage ?? this.view.usage, invalid: result.invalid ?? this.view.invalid,
      upgrades: result.upgrades ?? this.view.upgrades, freshDelays: result.delays,
      freshDownloads: result.downloads, freshUploads: result.uploads,
      sleeping: this.online ? result.sleeping ?? [] : [], excluded: this.online ? result.excluded ?? [] : this.excluded,
      distributed: distributed, testing: result.testing,
      recent: distributed && Number.isInteger(recent) && recent >= 0 && recent < count ? recent : -1 };
    const selected = result.selected === -1 ? AUTO_NODE : profile.nodes[result.selected];
    this.update(this.view, this.online ? selected : '');
    if (reportBlock) {
      this.onError(failure(31));
    }
    if (!result.testing && (result.delays.some((v: number): boolean => v !== 0) ||
      result.downloads.some((v: number): boolean => v !== 0) || result.uploads.some((v: number): boolean => v !== 0)) &&
      JSON.stringify(this.stable) !== JSON.stringify(data)) {
      this.stable = data;
      if (this.route) {
        this.store.remember(profile, data, this.route).catch((): void => {});
      }
    }
  }

  private async clearSpeed(profile: VpnProfile, generation: number): Promise<void> {
    if (this.view.testing) {
      throw new Error(failure(23));
    }
    // Clear the UI process's last offline results too, so a later latency
    // test cannot bring those speeds back into the merged view.
    const query = JSON.stringify({ op: 'clearSpeed', index: -1 });
    const task: Promise<string> = core.command(query);
    const reply = JSON.parse(await task) as Reply;
    if (reply.code !== 0) {
      throw new Error(failure(reply.code));
    }
    if (this.online) {
      const live = JSON.parse(await this.controller.nodeCommand('clearSpeed', -1)) as Reply;
      if (live.code !== 0) {
        throw new Error(failure(live.code));
      }
    }
    if (generation !== this.epoch) {
      throw new Error(failure(22));
    }
    const empty: Measurements = { delays: this.stable.delays, downloads: [], uploads: [] };
    this.last = '';
    this.stable = empty;
    const current = this.view;
    this.view = { values: empty, active: current.active, testing: false, freshDelays: current.freshDelays,
      freshDownloads: [], freshUploads: [],
      usage: current.usage, invalid: current.invalid, upgrades: current.upgrades, sleeping: current.sleeping, excluded: current.excluded,
      distributed: current.distributed, recent: current.recent };
    this.update(this.view, '');
    await this.store.clearSpeeds(profile);
  }

  async run(op: string, index: number, config: AppSettings, plan?: SpeedPlan): Promise<void> {
    const profile = this.profile;
    if (!profile || this.busy || this.loading) {
      throw new Error(failure(23));
    }
    clearTimeout(this.timer);
    this.busy = true;
    const generation = ++this.epoch;
    try {
      if (op === 'clearSpeed') {
        await this.clearSpeed(profile, generation);
        return;
      }
      // Live commands are validated by the running core. The editor's saved
      // configuration applies only to the next start and to offline tests.
      if (!this.online) {
        if (op === 'wake') {
          throw new Error(failure(19));
        }
        const chain = config.chainStatus !== undefined && config.chainStatus !== 'off';
        const mode = config.chainMode ?? 'profile';
        const service = chain && mode !== 'profile';
        if (service && (op === 'test' || op === 'speed')) {
          const provider = chainProvider(mode);
          if (!provider || provider !== config.chainConsent) {
            throw new Error(failure(provider ? 28 : 26));
          }
        }
        if (op === 'select') {
          if (this.excluded.includes(index)) {
            throw new Error('请先调整保留节点的筛选条件');
          }
          const name = index === -1 ? AUTO_NODE : profile.nodes[index];
          if (chain && !service && config.chainProfileId === profile.id && name === config.chainNode) {
            throw new Error(failure(27));
          }
          await this.store.select(profile.id, name);
          if (generation === this.epoch) {
            this.update(this.view, name);
          }
          return;
        }
      }
      let raw: string;
      try {
        raw = await this.request(op, index, config, plan);
      } catch (reason) {
        const message = (reason as Error).message;
        throw new Error(message === failure(22) || message === failure(26) ? message : failure(24));
      }
      if (generation !== this.epoch) {
        throw new Error(failure(22));
      }
      this.receive(raw, profile, op);
      if (op === 'select' && this.online) {
        this.controller.recheck();
      }
    } finally {
      if (generation === this.epoch) {
        this.busy = false;
        this.schedule(op === 'select' ? 200 : -1);
      }
    }
  }
}
