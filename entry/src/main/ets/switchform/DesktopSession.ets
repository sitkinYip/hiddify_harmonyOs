import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AUTO_NODE, ProfileStore, VpnProfile } from '../profiles/ProfileStore';
import { loadSettings } from '../settings/SettingsStore';
import { VpnController, VpnState } from '../vpn/VpnController';
import { cardLabel, cardRate, SwitchCards } from './SwitchCards';
import { readTicket } from './SystemActions';

interface LiveSelection {
  code: number;
  selected: number;
  active: number;
  distributed?: boolean;
  recent?: number;
}

function statusName(state: VpnState): string {
  switch (state) {
    case VpnState.Starting:
    case VpnState.Reloading: return 'starting';
    case VpnState.Connected: return 'on';
    case VpnState.Stopping: return 'stopping';
    case VpnState.Blocked: return 'blocked';
    case VpnState.Unconfirmed: return 'unconfirmed';
    case VpnState.Failed: return 'error';
    default: return 'off';
  }
}

export function cardCommand(context: common.Context, raw: string): string {
  if (!raw || raw.length > 2048) {
    return '';
  }
  try {
    const data = JSON.parse(raw) as Record<string, Object>;
    const id = data['hdyCard'];
    const op = data['hdyOp'];
    if (typeof id !== 'string' || (op !== 'connect' && op !== 'disconnect')) {
      return '';
    }
    const ticket = readTicket(context, id);
    return ticket && ticket === data['hdyTicket'] ? String(op) : '';
  } catch {
    return '';
  }
}

// The singleton UIAbility owns exactly one controller, including cold card
// calls where the system creates no WindowStage and therefore no Index page.
class DesktopSession {
  private context?: common.UIAbilityContext;
  private attaching?: Promise<void>;
  private cards: SwitchCards = new SwitchCards();
  private state: VpnState = VpnState.Idle;
  private detail: string = '';
  private nodes: string[] = [];
  private selected: string = '';
  private node: string = '';
  private proxy: boolean = false;
  private previous: number = 0;
  private up: number = 0;
  private down: number = 0;
  private upRate: string = '—';
  private downRate: string = '—';
  private polling: boolean = false;
  private busy: boolean = false;
  private epoch: number = 0;
  private returnTarget: string = '';
  private autoReturnUntil: number = 0;
  private visible: boolean = false;
  onChange?: (state: VpnState, detail: string) => void;
  onStats?: (up: number, down: number) => void;
  beforeCard?: (op: string) => Promise<boolean>;
  readonly controller: VpnController = new VpnController(
    (state: VpnState, detail: string): void => this.changed(state, detail),
    (up: number, down: number): void => this.onStats?.(up, down));

  constructor() {
    this.controller.onTraffic = (up: number, down: number): void => this.traffic(up, down);
  }

  init(context: common.UIAbilityContext): void {
    this.context = context;
    this.controller.proxyMode = (): boolean => this.proxy;
    this.render(true);
  }

  async attach(context: common.UIAbilityContext, fromCard: boolean = false): Promise<void> {
    if (!this.attaching) {
      this.attaching = this.controller.attach(context);
    }
    const pending = this.attaching;
    try {
      await pending;
    } catch {
      if (this.attaching === pending) {
        this.attaching = undefined;
      }
      throw new Error('无法连接 VPN 服务');
    }
    if (pending === this.attaching && !fromCard) {
      this.onChange?.(this.state, this.detail);
    }
  }

  setProfile(profile: VpnProfile | undefined, proxy: boolean, active: string = ''): void {
    const next = profile?.selected ?? '';
    const label = next === AUTO_NODE ? active : next;
    this.nodes = profile?.nodes ?? [];
    const changed = this.proxy !== proxy || this.selected !== next || this.node !== label;
    this.proxy = proxy;
    this.selected = next;
    this.node = label;
    if (changed) {
      this.render(true);
    }
  }

  foreground(value: boolean): void {
    this.visible = value;
    if (value) {
      // Repeating Connect while already connected (or Disconnect when
      // idle) does not produce a state change to trigger the return.
      this.finishShortcut();
    } else {
      this.cancelReturn();
    }
  }

  cancelReturn(): void {
    this.returnTarget = '';
  }

  shortcut(op: string): void {
    if (this.visible) {
      return;
    }
    this.autoReturnUntil = Date.now() + 15000;
    this.returnTarget = op === 'connect' || (op === 'toggle' &&
      (this.state === VpnState.Idle || this.state === VpnState.Failed)) ? 'on' : 'off';
  }

  private finishShortcut(): void {
    if (!this.returnTarget || this.returnTarget !== statusName(this.state)) {
      return;
    }
    this.cancelReturn();
    if (this.visible && this.context && Date.now() <= this.autoReturnUntil) {
      try {
        this.context.moveAbilityToBackground().catch((): void => {});
      } catch {
        // If the user already left the app, the system rejects the request.
      }
    }
  }

  private changed(state: VpnState, detail: string): void {
    const changed = state !== this.state;
    this.state = state;
    this.detail = detail;
    if (state !== VpnState.Connected) {
      this.previous = 0;
      this.upRate = '—';
      this.downRate = '—';
      if (this.selected === AUTO_NODE) {
        this.node = '';
      }
    }
    if (state === VpnState.Failed || state === VpnState.Blocked || state === VpnState.Unconfirmed) {
      this.cancelReturn();
    }
    this.onChange?.(state, detail);
    if (changed) {
      this.render(true);
      this.finishShortcut();
    }
  }

  private render(force: boolean = false, override: string = ''): void {
    if (this.context) {
      this.cards.update(this.context, {
        state: override || statusName(this.state), node: cardLabel(this.node), proxy: this.proxy,
        up: this.upRate, down: this.downRate
      }, force);
    }
  }

  private traffic(up: number, down: number): void {
    const now = Date.now();
    if (this.state !== VpnState.Connected || (this.previous && now - this.previous < 3500)) {
      return;
    }
    if (this.previous) {
      this.upRate = cardRate((up - this.up) * 1000 / (now - this.previous));
      this.downRate = cardRate((down - this.down) * 1000 / (now - this.previous));
    }
    this.previous = now;
    this.up = up;
    this.down = down;
    this.render();
    if (!this.visible && !this.polling && this.selected === AUTO_NODE) {
      this.refreshNode();
    }
  }

  private async refreshNode(): Promise<void> {
    this.polling = true;
    const session = this.controller.connectedSession();
    const nodes = this.nodes;
    const previous = this.node;
    try {
      const result = JSON.parse(await this.controller.nodeCommand('status', -1)) as LiveSelection;
      const index = result.distributed ? result.recent ?? -1 : result.active;
      if (!this.visible && previous === this.node && session &&
        this.controller.connectedSession() === session && nodes === this.nodes &&
        result.code === 0 && this.selected === AUTO_NODE && Number.isInteger(index)) {
        const name = nodes[index] ?? '';
        if (this.node !== name) {
          this.node = name;
          this.render();
        }
      }
    } catch {
      // The next sample retries after a handover.
    } finally {
      this.polling = false;
    }
  }

  async call(op: string): Promise<void> {
    const context = this.context;
    if (!context || this.busy || (op !== 'connect' && op !== 'disconnect')) {
      return;
    }
    this.busy = true;
    this.cancelReturn();
    const epoch = this.epoch;
    try {
      await this.attach(context, true);
      if (epoch !== this.epoch) {
        return;
      }
      const config = await loadSettings(context);
      if (epoch !== this.epoch) {
        return;
      }
      const idle = this.state === VpnState.Idle || this.state === VpnState.Failed;
      if ((op === 'connect') !== idle || this.state === VpnState.Starting ||
        this.state === VpnState.Stopping || this.state === VpnState.Reloading) {
        this.render(true);
        return;
      }
      if (!idle && config.killSwitch && config.killSwitchHold !== false) {
        this.render(true, 'blocked');
        return;
      }
      if (this.beforeCard && !await this.beforeCard(op)) {
        if (epoch === this.epoch) {
          this.render(true, idle ? 'error' : '');
        }
        return;
      }
      if (epoch !== this.epoch) {
        return;
      }
      if (op === 'disconnect') {
        await this.controller.disconnect();
        return;
      }
      const profiles = await new ProfileStore(context).list();
      if (epoch !== this.epoch) {
        return;
      }
      const profile = profiles[0];
      if (!profile || profile.needsLogin || (config.chainStatus !== 'off' &&
        profiles.some((item: VpnProfile): boolean => item.id === config.chainProfileId && !!item.needsLogin))) {
        this.render(true, 'error');
        return;
      }
      this.setProfile(profile, config.serviceMode === 'proxy' && !config.killSwitch);
      await this.controller.connect();
    } catch {
      if (epoch === this.epoch) {
        hilog.warn(0, 'Hiddify', 'Card operation unavailable');
        this.render(true, 'error');
      }
    } finally {
      if (epoch === this.epoch) {
        this.busy = false;
      }
    }
  }

  unbind(): void {
    this.controller.proxyMode = (): boolean => this.proxy;
    this.onStats = undefined;
    this.onChange = undefined;
    this.beforeCard = undefined;
  }

  destroy(): void {
    this.epoch++;
    this.cancelReturn();
    this.unbind();
    this.controller.detach();
    this.attaching = undefined;
    this.state = VpnState.Idle;
    this.detail = '';
    this.visible = false;
    this.busy = false;
    this.proxy = false;
    this.upRate = '—';
    this.downRate = '—';
    this.previous = 0;
    this.node = '';
    this.nodes = [];
    this.selected = '';
    this.render(true);
    this.context = undefined;
  }
}

export const desktopSession = new DesktopSession();
