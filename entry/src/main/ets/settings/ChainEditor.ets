import { AUTO_NODE, VpnProfile } from '../profiles/ProfileStore';
import { AppSettings, chainProvider, copySettings, validateChainSelection } from './SettingsStore';
import { HdyChoice, HdySetting } from './SettingsWidgets';
import { HdyChainProvider } from './ChainProvider';
import { copyProviderHops, ProviderHops, providerValues } from './ProviderOptions';
import { HdyNodeIcon } from '../components/HdyNodeIcon';
import { nodeLabel } from '../components/NodeRegion';

export interface ChainSelection {
  profileId: string;
  endpoint: string;
  group: boolean;
}

function chainNodes(profiles: VpnProfile[], profileId: string): string[] {
  const current = profiles[0];
  const nodes = profiles.find((item: VpnProfile): boolean => item.id === profileId)?.nodes ?? [];
  if (!current || (profileId === current.id && nodes.length < 2)) {
    return [];
  }
  return nodes.filter((tag: string): boolean =>
    tag !== AUTO_NODE && (profileId !== current.id || tag !== current.selected));
}

@Component
export struct HdyChainEditor {
  @Prop config: AppSettings;
  @Prop profiles: VpnProfile[];
  @Link selection: ChainSelection;
  @Prop initialDirection: string = '';
  @Prop initialMethod: string = '';
  onOpen: (page: string) => void = (_page: string): void => {};
  onCommit: (data: AppSettings) => void = (_data: AppSettings): void => {};
  onProfiles?: () => void;
  onNodes?: () => void;
  @State private mode: string = 'off';
  @State private method: string = 'profile';
  @State private consent: string = '';
  @State private region: string = '';
  @State private hops: ProviderHops = copyProviderHops();
  @State private errorText: string = '';

  aboutToAppear(): void {
    this.mode = this.config.chainStatus ?? 'off';
    this.method = this.config.chainMode ?? 'profile';
    this.consent = this.config.chainConsent ?? '';
    this.region = this.config.psiphonRegion ?? '';
    this.hops = copyProviderHops(this.config.providerHops);
    if (this.method === 'psiphon') {
      this.remember('region', this.region);
    } else if (chainProvider(this.method) === 'warp') {
      this.remember('tunnel', this.method);
      if (this.mode === 'unblocker' && !this.hops.unblocker['endpoint']) {
        // Preserve pre-migration service grants, which never used discovery.
        this.remember('endpoint', 'profile');
      }
    }
    this.selection = {
      profileId: this.config.chainProfileId || this.profiles[0]?.id || '',
      endpoint: this.config.chainNode ?? '', group: this.config.chainGroup === true
    };
    if (['unblocker', 'extra_security'].includes(this.initialDirection)) {
      this.chooseMode(this.initialDirection);
      if (this.initialMethod === 'warp') {
        this.chooseMethod(providerValues(this.hops, this.mode)['tunnel'] ?? 'warp_auto');
      } else if (this.initialMethod === 'profile' || this.initialMethod === 'psiphon') {
        this.chooseMethod(this.initialMethod);
      }
    }
  }

  private extra(): VpnProfile | undefined {
    return this.profiles.find((item: VpnProfile): boolean => item.id === this.selection.profileId);
  }

  private mainLabel(): string {
    const current = this.profiles[0];
    return current ? current.name + ' · ' + (current.selected === AUTO_NODE ? '自动选择' : nodeLabel(current.selected)) : '';
  }

  private setValues(values: Record<string, string>): void {
    const next = copyProviderHops(this.hops);
    if (this.mode === 'unblocker') {
      next.unblocker = values;
    } else {
      next.extraSecurity = values;
    }
    this.hops = next;
    this.errorText = '';
  }

  private remember(key: string, value: string): void {
    const next = copyProviderHops(this.hops);
    providerValues(next, this.mode)[key] = value;
    this.hops = next;
  }

  private defaultEndpoint(): void {
    if (this.mode === 'unblocker' && chainProvider(this.method) === 'warp' && !this.hops.unblocker['endpoint']) {
      this.remember('endpoint', 'scan');
    }
  }

  private chooseMode(mode: string): void {
    if (this.mode !== mode) {
      this.mode = mode;
      this.errorText = '';
      this.consent = '';
      if (mode === 'off') {
        this.method = 'profile';
      } else {
        const values = providerValues(this.hops, mode);
        this.region = values['region'] ?? '';
        if (chainProvider(this.method) === 'warp') {
          this.method = values['tunnel'] ?? 'warp_auto';
          this.defaultEndpoint();
        }
      }
    }
  }

  private chooseMethod(method: string): void {
    if (this.method !== method) {
      this.method = method;
      this.defaultEndpoint();
      this.region = providerValues(this.hops, this.mode)['region'] ?? '';
      this.consent = '';
      this.errorText = '';
    }
  }

  private canCommit(): boolean {
    if (this.mode === 'off') {
      return true;
    }
    return this.profiles.length > 0 &&
      (this.method === 'profile' || (!!this.consent && this.consent === chainProvider(this.method)));
  }

  private hopLabel(): string {
    if (this.method !== 'profile') {
      return this.method === 'psiphon' ? 'Psiphon' : 'Cloudflare WARP';
    }
    if (this.selection.group && this.selection.endpoint === AUTO_NODE && this.extra()?.nodes.length) {
      return '自动选择 · 最低延迟';
    }
    return chainNodes(this.profiles, this.selection.profileId).includes(this.selection.endpoint) ? nodeLabel(this.selection.endpoint) : '未选择节点';
  }

  private openPage(page: string): void {
    this.errorText = '';
    this.onOpen(page);
  }

  private commit(): void {
    const next = copySettings(this.config);
    next.chainStatus = this.mode;
    next.chainMode = this.mode === 'off' ? 'profile' : this.method;
    next.chainConsent = next.chainMode === 'profile' ? '' : this.consent;
    next.psiphonRegion = next.chainMode === 'psiphon' ? this.region : '';
    if (next.chainMode === 'psiphon') {
      this.remember('region', this.region);
    } else if (chainProvider(next.chainMode) === 'warp') {
      this.remember('tunnel', next.chainMode);
    }
    if (this.hops.keepServer || this.config.providerHops || Object.keys(this.hops.unblocker).length ||
      Object.keys(this.hops.extraSecurity).length) {
      next.providerHops = copyProviderHops(this.hops);
    }
    const useProfile = this.mode !== 'off' && next.chainMode === 'profile';
    next.chainGroup = useProfile && this.selection.group ? true : undefined;
    next.chainProfileId = useProfile ? this.selection.profileId : '';
    next.chainNode = useProfile ? this.selection.endpoint : '';
    this.errorText = validateChainSelection(next, this.profiles[0]?.id ?? '', this.profiles[0]?.selected ?? '',
      useProfile ? (this.extra()?.nodes ?? []) : []);
    if (!this.errorText) {
      this.onCommit(next);
    }
  }

  @Builder
  routePoint(name: string, role: string) {
    Row({ space: 14 }) {
      Circle().width(10).height(10).fill($r('app.color.ui_accent'))
      Column({ space: 4 }) {
        Text(name).fontSize(16).fontColor($r('app.color.ui_text'))
        if (role) {
          Row({ space: 6 }) {
            if (role === 'main' && this.profiles.length) {
              HdyNodeIcon({ label: this.profiles[0].selected, automatic: this.profiles[0].selected === AUTO_NODE, diameter: 20 })
            } else if (role === 'hop' && this.method === 'profile' && this.selection.endpoint) {
              HdyNodeIcon({ label: this.selection.endpoint, automatic: this.selection.endpoint === AUTO_NODE, diameter: 20 })
            }
            Text(role === 'main' ? this.mainLabel() : this.hopLabel())
              .id('hdy-chain-' + role + '-label')
              .fontSize(14)
              .fontColor($r('app.color.ui_secondary'))
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          .width('100%')
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ left: 10, right: 8 })
  }

  @Builder
  connector() {
    Row()
      .width(1.5)
      .height(22)
      .margin({ left: 14.25, top: 3, bottom: 3 })
      .backgroundColor($r('app.color.ui_accent'))
      .opacity(0.36)
  }

  @Builder
  extraHop() {
    this.routePoint(this.mode === 'unblocker' ? '前置代理' : '落地代理', 'hop')
    this.connector()
  }

  @Builder
  overview() {
    Scroll() {
      Column({ space: 12 }) {
        HdyChoice({ options: ['off', 'unblocker', 'extra_security'], labels: ['关闭', '前置代理', '落地代理'],
          choice: this.mode, onPick: (mode: string): void => this.chooseMode(mode) })
          .id('hdy-chain-mode')
        if (this.profiles.length > 0) {
          if (this.mode !== 'off') {
            HdyChoice({ options: ['profile', 'warp', 'psiphon'], labels: ['配置文件', 'WARP', 'Psiphon'],
              choice: chainProvider(this.method) || 'profile', onPick: (provider: string): void => {
                if (provider !== chainProvider(this.method)) {
                  this.chooseMethod(provider === 'warp' ?
                    (providerValues(this.hops, this.mode)['tunnel'] ?? 'warp_auto') : provider);
                }
              } })
              .id('hdy-chain-provider')
          }
          Column() {
            this.routePoint('应用', '')
            this.connector()
            if (this.mode === 'unblocker') {
              this.extraHop()
            }
            this.routePoint('主配置文件', 'main')
            this.connector()
            if (this.mode === 'extra_security') {
              this.extraHop()
            }
            this.routePoint('目标地址', '')
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .margin({ top: 10, bottom: 8 })
          if (this.mode !== 'off' && this.method === 'profile') {
            Divider().color($r('app.color.ui_divider'))
            HdySetting({ label: '代理配置文件', icon: $r('sys.symbol.doc_text'),
              summary: this.extra()?.name ?? '请选择', onOpen: (): void => this.openPage('chainProfile') })
              .id('hdy-chain-profile')
            HdySetting({ label: this.selection.group ? '节点组' : '固定节点', icon: $r('sys.symbol.paperplane'),
              summary: this.selection.group ? this.hopLabel() : '',
              onOpen: (): void => this.openPage('chainNode') })
              .id('hdy-chain-node')
              .enabled(this.extra() !== undefined)
            if (this.extra() && chainNodes(this.profiles, this.selection.profileId).length === 0) {
              Text('此配置没有其他可用节点，请选择另一个配置文件。')
                .fontSize(14).fontColor($r('app.color.ui_secondary'))
            }
          } else if (this.mode !== 'off') {
            Divider().color($r('app.color.ui_divider'))
            HdyChainProvider({
              entryHop: this.mode === 'unblocker', values: providerValues(this.hops, this.mode),
              onValues: (values: Record<string, string>): void => this.setValues(values),
              method: this.method, region: this.region, consent: this.consent,
              onMethod: (method: string): void => {
                this.remember('tunnel', method);
                this.chooseMethod(method);
              },
              onRegion: (region: string): void => {
                this.region = region;
                this.remember('region', region);
              },
              onConsent: (provider: string): void => { this.consent = provider; }
            })
            if (this.mode === 'extra_security' && this.onNodes) {
              HdySetting({ label: '选择主节点', icon: $r('sys.symbol.paperplane'),
                onOpen: (): void => { this.onNodes?.(); } })
                .id('hdy-chain-main-node')
            }
            Text(this.mode === 'extra_security' ?
              '测速和选优只测主节点。连接后，实际流量仍经过落地代理。' :
              '未连接时测速也会启动前置服务。')
              .fontSize(14)
              .fontColor($r('app.color.ui_secondary'))
          }
          HdySetting({
            label: '保持 Psiphon 服务器', icon: $r('sys.symbol.network_acceleration'), switchRow: true,
            summary: '连接 Psiphon 时优先等待上次的服务器，尽量保持出口 IP 不变。',
            checked: this.hops.keepServer, onSwitch: (value: boolean): void => {
              const next = copyProviderHops(this.hops);
              next.keepServer = value;
              this.hops = next;
            }
          }).id('hdy-provider-keep')
        } else if (this.onProfiles) {
          HdySetting({ label: '添加配置文件', icon: $r('sys.symbol.plus'),
            onOpen: (): void => { this.onProfiles?.(); } })
        }
        if (this.errorText) {
          Text(this.errorText).fontSize(14).fontColor($r('app.color.ui_error'))
        }
        Button('确定')
          .id('hdy-chain-save')
          .width('100%')
          .height(48)
          .enabled(this.canCommit())
          .backgroundColor($r('app.color.ui_accent'))
          .fontColor($r('app.color.ui_control'))
          .onClick((): void => this.commit())
      }
      .width('100%')
      .padding({ top: 10, bottom: 18 })
    }
    .scrollBar(BarState.Off)
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
  }

  build() {
    this.overview()
  }
}

// Only the selection is shared. The editor keeps its form, scroll offset and
// provider consent while each picker gets a fresh search field and list.
@Component
export struct HdyChainPicker {
  @Prop profiles: VpnProfile[];
  @Prop page: string;
  @Link selection: ChainSelection;
  onOpen: (page: string) => void = (_page: string): void => {};
  @State private query: string = '';
  @State private pageLimit: number = 64;

  private validNodes(): string[] {
    return chainNodes(this.profiles, this.selection.profileId);
  }

  private visibleNodes(): string[] {
    const needle = this.query.trim().toLowerCase();
    return this.validNodes().filter((node: string): boolean => node.toLowerCase().includes(needle))
      .slice(0, this.pageLimit);
  }

  private selectProfile(id: string): void {
    if (this.selection.profileId !== id) {
      this.selection.profileId = id;
      this.selection.group = id !== this.profiles[0]?.id;
      this.selection.endpoint = this.selection.group ? AUTO_NODE : '';
    }
    this.onOpen(this.selection.endpoint ? 'chain' : 'chainNode');
  }

  @Builder
  itemLabel(label: string, active: boolean) {
    Row({ space: 12 }) {
      if (this.page === 'chainNode') {
        HdyNodeIcon({ label: label, automatic: label === AUTO_NODE, diameter: 26 })
      }
      Text(this.page === 'chainNode' ? (label === AUTO_NODE ? '自动选择 · 最低延迟' : nodeLabel(label)) : label)
        .fontSize(16)
        .fontColor(active ? $r('app.color.ui_accent') : $r('app.color.ui_text'))
        .layoutWeight(1)
      if (active) {
        SymbolGlyph($r('sys.symbol.checkmark')).fontSize('18vp').fontColor([$r('app.color.ui_accent')])
      }
    }
    .width('100%')
    .padding(12)
    .constraintSize({ minHeight: 54 })
    .borderRadius(16)
    .backgroundColor(active ? $r('app.color.ui_container') : Color.Transparent)
  }

  build() {
    Column({ space: 8 }) {
      if (this.page === 'chainProfile') {
        List({ space: 4 }) {
          ForEach(this.profiles, (item: VpnProfile, index: number) => {
            ListItem() {
              this.itemLabel(item.name, item.id === this.selection.profileId)
            }
            .id('hdy-chain-profile-' + index)
            .onClick((): void => this.selectProfile(item.id))
          }, (item: VpnProfile): string => item.id)
        }
        .scrollBar(BarState.Off)
        .width('100%')
        .layoutWeight(1)
      } else if (this.page === 'chainNode') {
        Search({ placeholder: '搜索节点' })
          .height(46)
          .onChange((s: string): void => {
            this.query = s;
            this.pageLimit = 64;
          })
        if (this.visibleNodes().length === 0) {
          Text(this.query ? '未找到节点' : '此配置没有其他可用节点')
            .fontSize(15).fontColor($r('app.color.ui_secondary')).margin({ top: 16 })
        }
        List({ space: 4 }) {
          if (!this.query && this.selection.profileId !== this.profiles[0]?.id &&
            this.profiles.some((item: VpnProfile): boolean => item.id === this.selection.profileId)) {
            ListItem() {
              this.itemLabel(AUTO_NODE, this.selection.endpoint === AUTO_NODE)
            }
            .id('hdy-chain-auto')
            .onClick((): void => {
              this.selection.group = true;
              this.selection.endpoint = AUTO_NODE;
              this.onOpen('chain');
            })
          }
          ForEach(this.visibleNodes(), (name: string, index: number) => {
            ListItem() {
              this.itemLabel(name, name === this.selection.endpoint)
            }
            .id('hdy-chain-candidate-' + index)
            .onClick((): void => {
              this.selection.endpoint = name;
              this.onOpen('chain');
            })
          }, (name: string): string => name)
        }
        .scrollBar(BarState.Off)
        .width('100%')
        .layoutWeight(1)
        .onReachEnd((): void => {
          if (this.pageLimit < this.validNodes().length && this.visibleNodes().length === this.pageLimit) {
            this.pageLimit += 64;
          }
        })
      }
    }
    .width('100%')
    .height('100%')
  }
}
