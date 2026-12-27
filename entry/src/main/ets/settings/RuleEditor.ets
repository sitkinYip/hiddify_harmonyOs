import { RouteRule, RuleSet, BUILTIN_FILES, splitEntries, validateRule, entersVpn } from './SettingsStore';
import { GROUP_MODES, FILE_LABELS, RULE_ACTIONS, RULE_ACTION_NAMES, proxyExpression, SourceApp,
  parseProxyExpression, ruleMatches, sourceRows, SOURCE_ACTIONS, SOURCE_ACTION_NAMES } from './RouteModel';
import { common } from '@kit.AbilityKit';
import { CatalogStore } from './AppCatalog';
import { loadOwnerBindings, OwnerBinding, ownerBindingsExpiry, ownerBundle } from './OwnerBindings';
import { util } from '@kit.ArkTS';
import core from 'libhiddify.so';
import { HdyChoice, HdyField } from './SettingsWidgets';

@Component
export struct HdyRuleEditor {
  @Prop initial: RouteRule;
  @Prop sets: RuleSet[] = [];
  @Prop nodes: string[] = [];
  @Prop chained: boolean = false;
  @Prop vpnMode: boolean = true;
  @Prop appMode: string = 'all';
  @Prop apps: string[] = [];
  @Prop serverless: boolean = false;
  @Prop enablingSource: boolean = false;
  onCommit: (rule: RouteRule) => void = (_rule: RouteRule): void => {};
  @State private ruleName: string = '';
  @State private actionKey: string = 'proxy';
  @State private netKey: string = 'all';
  @State private domains: string = '';
  @State private suffixes: string = '';
  @State private keywords: string = '';
  @State private cidrs: string = '';
  @State private ports: string = '';
  @State private expressions: string = '';
  @State private sourceIps: string = '';
  @State private sourcePorts: string = '';
  @State private protocols: string = '';
  @State private checking: boolean = false;
  @State private mode: string = 'all';
  @State private filter: string = '';
  @State private preview: string = '';
  @State private picked: string[] = [];
  @State private expanded: boolean = false;
  @State private packages: string[] = [];
  @State private showSources: boolean = false;
  @State private sourceQuery: string = '';
  @State private sourceResults: SourceApp[] = [];
  @State private sourceLimit: number = 10;
  @State private loadingSources: boolean = false;
  @State private sourceNotice: string = '';
  private available: SourceApp[] = [];
  private bindings: OwnerBinding[] = [];
  private sourceTimer: number = -1;
  private timer: number = -1;
  private epoch: number = 0;
  private disposed: boolean = false;
  @State private errorText: string = '';

  aboutToAppear(): void {
    this.ruleName = this.initial.name;
    this.actionKey = this.initial.outbound;
    this.netKey = this.initial.network;
    this.domains = this.initial.domains.join('\n');
    this.suffixes = this.initial.domainSuffixes.join('\n');
    this.keywords = this.initial.domainKeywords.join('\n');
    this.cidrs = this.initial.ipCidrs.join('\n');
    this.ports = this.initial.ports.join('\n');
    this.expressions = this.initial.domainRegexes?.join('\n') ?? '';
    this.sourceIps = this.initial.sourceIPCidrs?.join('\n') ?? '';
    this.sourcePorts = this.initial.sourcePorts?.join('\n') ?? '';
    this.protocols = this.initial.protocols?.join(', ') ?? '';
    this.picked = this.initial.ruleSets?.slice() ?? [];
    this.packages = this.initial.packageNames?.slice() ?? [];
    if (this.packages.length) {
      this.showSources = true;
      this.loadSources();
    }
    const entry = parseProxyExpression(this.initial.proxyFilter ?? '');
    this.mode = entry.mode;
    this.filter = entry.text;
    this.schedule();
  }

  aboutToDisappear(): void {
    this.disposed = true;
    clearTimeout(this.timer);
    clearTimeout(this.sourceTimer);
    this.epoch++;
  }

  private schedule(): void {
    clearTimeout(this.timer);
    const token = ++this.epoch;
    this.preview = '';
    const filter = proxyExpression(this.mode, this.filter);
    if (filter && this.actionKey === 'proxy') {
      this.timer = setTimeout((): void => { this.check(filter, token); }, 270);
    }
  }

  private async check(filter: string, token: number): Promise<void> {
    try {
      const members = await ruleMatches(filter, this.nodes);
      if (this.epoch === token) {
        const scoped = this.packages.length > 0;
        this.preview = this.chained ? (scoped ? '安全链不支持为来源应用指定节点' : '安全链已启用，使用主代理') :
          (members.length ? '匹配 ' + members.length + ' 个节点 · ' + this.nodes[members[0]] :
          (scoped ? '来源应用规则需要匹配到节点' : '没有匹配节点，使用主代理'));
      }
    } catch {
      if (this.epoch === token) {
        this.preview = '请检查节点正则表达式';
      }
    }
  }

  private toggleFile(file: string): void {
    this.picked = this.picked.includes(file) ? this.picked.filter((f: string): boolean => f !== file) :
      this.picked.concat(file);
  }

  private updateSources(): void {
    this.sourceLimit = 10;
    this.sourceResults = sourceRows(this.available, this.packages, this.sourceQuery);
    if (!this.vpnMode) {
      this.sourceNotice = '请先切换到 VPN 模式';
    } else if (this.serverless) {
      this.sourceNotice = '请先选择含代理节点的配置';
    } else if (!this.available.length) {
      this.sourceNotice = '清单缺失或已过期，请在电脑上同步来源应用';
    } else if (this.packages.some((name: string): boolean =>
      !this.available.some((app: SourceApp): boolean => app.bundleName === name))) {
      this.sourceNotice = '部分应用不在有效清单中，请移除或在电脑上同步来源应用';
    } else {
      this.sourceNotice = '';
    }
  }

  private async loadSources(): Promise<void> {
    if (this.loadingSources) {
      return;
    }
    this.loadingSources = true;
    clearTimeout(this.sourceTimer);
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const catalog = new CatalogStore(context);
    const labels = new Map<string, string>();
    let bindings: OwnerBinding[] = [];
    try {
      if (this.vpnMode && !this.serverless) {
        bindings = await loadOwnerBindings(context.filesDir);
      }
      if (bindings.length) {
        // Catalog entries supply display names only. Neither manual entries
        // nor imported lists can add a package to the available bindings.
        for (const app of (await catalog.load()).apps) {
          labels.set(app.bundleName, app.label);
        }
      }
    } catch {
      // Labels are optional. A missing binding snapshot leaves no candidates.
    } finally {
      await catalog.close();
    }
    if (this.disposed) {
      return;
    }
    this.loadingSources = false;
    const remaining = ownerBindingsExpiry(bindings) - Date.now();
    this.bindings = remaining > 0 ? bindings : [];
    this.available = this.bindings.map((binding: OwnerBinding): SourceApp => {
      return { bundleName: binding.bundleName, label: labels.get(binding.bundleName) ?? '', available: true };
    });
    this.updateSources();
    if (remaining > 0) {
      this.sourceTimer = setTimeout((): void => {
        this.bindings = [];
        this.available = [];
        this.updateSources();
      }, remaining);
    }
  }

  private toggleSource(item: SourceApp): void {
    const scoped = this.packages.length > 0;
    this.errorText = '';
    if (this.packages.includes(item.bundleName)) {
      this.packages = this.packages.filter((name: string): boolean => name !== item.bundleName);
      if (!item.available) {
        this.updateSources();
      }
    } else if (!entersVpn(this.appMode, this.apps, item.bundleName)) {
      this.errorText = '请先在分应用路由中将此应用纳入 VPN';
      return;
    } else if (item.available && SOURCE_ACTIONS.includes(this.actionKey) && this.packages.length < 256 &&
      this.available.some((app: SourceApp): boolean => app.bundleName === item.bundleName)) {
      this.packages = this.packages.concat(item.bundleName);
    }
    if (scoped !== (this.packages.length > 0)) {
      this.schedule();
    }
  }

  private async verifySources(names: string[]): Promise<string> {
    if (!this.vpnMode) {
      return '请先切换到 VPN 模式';
    }
    if (this.serverless) {
      return '请先选择含代理节点的配置';
    }
    if (names.some((name: string): boolean => !entersVpn(this.appMode, this.apps, name))) {
      return '请先在分应用路由中将所选应用纳入 VPN，或移除未纳入的应用';
    }
    const invalid = '清单已失效或发生变化，请在电脑上同步来源应用后重新核对';
    if (this.loadingSources || ownerBindingsExpiry(this.bindings) <= Date.now()) {
      return invalid;
    }
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const live = await loadOwnerBindings(context.filesDir);
      if (ownerBindingsExpiry(live) <= Date.now()) {
        return invalid;
      }
      for (const name of names) {
        const prior = this.bindings.find((b: OwnerBinding): boolean => b.bundleName === name);
        const next = live.find((b: OwnerBinding): boolean => b.bundleName === name);
        if (!prior || !next || prior.uid !== next.uid || prior.accessTokenId !== next.accessTokenId ||
          ownerBundle(live, next.uid) !== name) {
          return invalid;
        }
      }
      return '';
    } catch {
      return invalid;
    }
  }

  private async commit(): Promise<void> {
    const candidate: RouteRule = {
      id: this.initial.id, enabled: this.initial.enabled || this.enablingSource, name: this.ruleName.trim(),
      outbound: this.actionKey, network: this.netKey,
      ruleSets: this.picked.slice(), proxyFilter: this.actionKey === 'proxy' ? proxyExpression(this.mode, this.filter) : '',
      domains: splitEntries(this.domains.toLowerCase()),
      domainSuffixes: splitEntries(this.suffixes.toLowerCase()),
      domainKeywords: splitEntries(this.keywords.toLowerCase()),
      ipCidrs: splitEntries(this.cidrs.toLowerCase()),
      domainRegexes: Array.from(new Set<string>(this.expressions.split(/\r?\n/).map((s: string): string =>
        s.trim()).filter((s: string): boolean => s.length > 0))),
      sourceIPCidrs: splitEntries(this.sourceIps.toLowerCase()),
      sourcePorts: splitEntries(this.sourcePorts.replace(/(\d)-(\d)/g, '$1:$2')),
      protocols: splitEntries(this.protocols.toLowerCase()),
      ports: splitEntries(this.ports.replace(/(\d)-(\d)/g, '$1:$2'))
    };
    if (this.packages.length) {
      candidate.packageNames = this.packages.slice();
    }
    this.errorText = validateRule(candidate);
    if (this.enablingSource && !this.packages.length) {
      this.errorText = '请核对来源应用后启用。要移除来源限制，请先返回编辑规则。';
    }
    if (!this.errorText && this.mode !== 'all' && candidate.outbound === 'proxy' && !candidate.proxyFilter) {
      this.errorText = '请填写要匹配的节点名称或表达式';
    }
    if (!this.errorText && candidate.proxyFilter) {
      this.checking = true;
      try {
        const scoped = !!candidate.packageNames?.length && candidate.enabled;
        const members = await ruleMatches(candidate.proxyFilter, scoped ? this.nodes : []);
        if (scoped && !members.length) {
          this.errorText = '来源应用规则需要匹配到节点，请调整节点筛选';
        }
      } catch {
        this.errorText = '请检查节点正则表达式，使用 Go RE2 语法';
      } finally {
        this.checking = false;
      }
    }
    if (!this.errorText && candidate.domainRegexes?.length) {
      this.checking = true;
      try {
        const text = '{"version":1,"rules":[{"domain_regex":' + JSON.stringify(candidate.domainRegexes) + '}]}';
        const data = util.TextEncoder.create('utf-8').encodeInto(text);
        if (await core.validateRules(data.buffer, false) !== 1) {
          this.errorText = '请检查域名正则表达式，使用 Go RE2 语法';
        }
      } catch {
        this.errorText = '无法校验正则表达式';
      } finally {
        this.checking = false;
      }
    }
    if (!this.errorText && !this.disposed && candidate.packageNames?.length) {
      this.checking = true;
      this.errorText = await this.verifySources(candidate.packageNames);
      this.checking = false;
    }
    if (!this.errorText && !this.disposed) {
      this.onCommit(candidate);
    }
  }

  @Builder
  sourceRow(item: SourceApp) {
    Row({ space: 8 }) {
      Column({ space: 2 }) {
        Text(item.label || item.bundleName).fontSize(15).fontColor($r('app.color.ui_text'))
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (item.label && item.label !== item.bundleName) {
          Text(item.bundleName).fontSize(12).fontColor($r('app.color.ui_secondary'))
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        if (!item.available) {
          Text('不可用，点按移除').fontSize(13).fontColor($r('app.color.ui_error'))
        } else if (!entersVpn(this.appMode, this.apps, item.bundleName)) {
          Text('请先在分应用路由中纳入 VPN').fontSize(13).fontColor($r('app.color.ui_secondary'))
        }
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Checkbox().select(this.packages.includes(item.bundleName)).selectedColor($r('app.color.ui_accent'))
        .enabled(this.packages.includes(item.bundleName) || entersVpn(this.appMode, this.apps, item.bundleName))
        .hitTestBehavior(HitTestMode.None)
    }.width('100%').constraintSize({ minHeight: 52 }).accessibilityGroup(true)
      .padding({ top: 5, bottom: 5 }).accessibilitySelected(this.packages.includes(item.bundleName))
      .onClick((): void => this.toggleSource(item))
  }

  @Builder
  sourcePicker() {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text('来源应用 · 实验').fontSize(15).fontColor($r('app.color.ui_text')).layoutWeight(1)
        Text(this.packages.length ? this.packages.length + ' 个' : '不限')
          .fontSize(14).fontColor($r('app.color.ui_secondary'))
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize('14vp').fontColor([$r('app.color.ui_secondary')])
          .rotate({ angle: this.showSources ? 90 : 0 })
      }.constraintSize({ minHeight: 48 }).width('100%').id('hdy-route-sources').accessibilityGroup(true)
        .onClick((): void => {
          this.getUIContext().animateTo({ duration: 210, curve: Curve.EaseOut }, (): void => {
            this.showSources = !this.showSources;
          });
          if (this.showSources) {
            this.loadSources();
          }
        })
      if (this.showSources) {
        Text('仅代理或拦截，不匹配 DNS。24 小时后暂停所选应用的新连接。重装应用可能导致误匹配，请在电脑上重新同步。')
          .width('100%').fontSize(13).lineHeight(19).fontColor($r('app.color.ui_secondary'))
        if (this.loadingSources) {
          LoadingProgress().width(32).height(32).color($r('app.color.ui_accent'))
        } else {
          if (this.sourceNotice) {
            Text(this.sourceNotice).width('100%').fontSize(14).fontColor($r('app.color.ui_error'))
          }
          if (!SOURCE_ACTIONS.includes(this.actionKey)) {
            Text('请先选择代理或拦截').width('100%').fontSize(14).fontColor($r('app.color.ui_secondary'))
          } else if (this.packages.length || !this.sourceNotice) {
            Row({ space: 6 }) {
              Search({ value: this.sourceQuery, placeholder: '搜索应用名或包名' })
                .id('hdy-route-source-search').height(44).layoutWeight(1)
                .onChange((query: string): void => { this.sourceQuery = query; this.updateSources(); })
              if (this.packages.length) {
                Button('清除').id('hdy-route-source-clear').height(44).fontSize(14)
                  .backgroundColor(Color.Transparent).fontColor($r('app.color.ui_accent'))
                  .onClick((): void => { this.packages = []; this.updateSources(); this.schedule(); })
              }
            }.width('100%')
            if (this.packages.length >= 256) {
              Text('最多选择 256 个应用').fontSize(13).fontColor($r('app.color.ui_secondary'))
            }
            if (!this.sourceResults.length) {
              Text('没有匹配的应用').fontSize(14).fontColor($r('app.color.ui_secondary'))
            }
            ForEach(this.sourceResults.slice(0, this.sourceLimit), (item: SourceApp, i: number) => {
              Column() {
                this.sourceRow(item)
              }.id('hdy-route-source-' + i)
            }, (item: SourceApp): string => item.bundleName + ':' + item.label + ':' + item.available)
            if (this.sourceResults.length > this.sourceLimit) {
              Button('显示更多').height(44).fontSize(14).backgroundColor(Color.Transparent)
                .fontColor($r('app.color.ui_accent')).onClick((): void => { this.sourceLimit += 20; })
            }
          }
        }
      }
      if (!this.packages.length && this.initial.packageNames?.length) {
        Text('来源限制已移除，保存后规则会匹配所有应用。')
          .width('100%').fontSize(14).fontColor($r('app.color.ui_error'))
      }
    }.width('100%').backgroundColor($r('app.color.ui_surface')).borderRadius(16)
      .padding({ left: 14, right: 14, bottom: this.showSources ? 12 : 0 })
  }

  @Builder
  reference(file: string, label: string) {
    Row({ space: 8 }) {
      Text(label).fontSize(15).fontColor($r('app.color.ui_text')).layoutWeight(1)
        .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
      Checkbox().select(this.picked.includes(file)).selectedColor($r('app.color.ui_accent'))
        .hitTestBehavior(HitTestMode.None)
    }.width('100%').constraintSize({ minHeight: 46 }).accessibilityGroup(true)
    .accessibilitySelected(this.picked.includes(file)).onClick((): void => this.toggleFile(file))
  }

  @Builder
  caption(label: string) {
    Text(label)
      .fontSize(14)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.ui_accent'))
  }

  build() {
    Column({ space: 10 }) {
      Scroll() {
        Column({ space: 14 }) {
          HdyField({ label: '名称', textValue: this.ruleName, hint: '规则名称',
            onEdit: (s: string): void => { this.ruleName = s; } })
          this.caption('匹配时出站')
          HdyChoice({ options: this.packages.length ? SOURCE_ACTIONS : RULE_ACTIONS,
            labels: this.packages.length ? SOURCE_ACTION_NAMES : RULE_ACTION_NAMES, choice: this.actionKey,
            onPick: (s: string): void => { this.actionKey = s; this.schedule(); } })
          this.sourcePicker()
          if (this.actionKey === 'proxy') {
            this.caption('节点名称')
            HdyChoice({ options: GROUP_MODES, labels: ['全部', '包含', '精确', '正则'], choice: this.mode,
              onPick: (s: string): void => { this.mode = s; this.schedule(); } }).id('hdy-route-filter-mode')
            if (this.mode !== 'all') {
              TextInput({ text: this.filter, placeholder: this.mode === 'regex' ? 'RE2 · Tokyo|东京' : '节点名称' })
                .maxLength(512).enableAutoFill(false).height(48).id('hdy-route-filter')
                .onChange((s: string): void => { this.filter = s; this.schedule(); })
              if (this.preview) {
                Text(this.preview).fontSize(14).fontColor($r('app.color.ui_secondary'))
                  .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).id('hdy-route-matches')
              }
            }
          }
          this.caption('目标地址 · 满足任一项')
          Column() {
            Row({ space: 8 }) {
              Text('引用规则集').fontSize(15).fontColor($r('app.color.ui_text')).layoutWeight(1)
              Text(this.picked.length ? this.picked.length + ' 个' : '未选择')
                .fontSize(14).fontColor($r('app.color.ui_secondary'))
              SymbolGlyph($r('sys.symbol.chevron_right')).fontSize('14vp').fontColor([$r('app.color.ui_secondary')])
                .rotate({ angle: this.expanded ? 90 : 0 })
            }.height(48).id('hdy-route-references').accessibilityGroup(true)
            .onClick((): void => {
              this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseOut }, (): void => {
                this.expanded = !this.expanded;
              });
            })
            if (this.expanded) {
              ForEach(this.sets, (s: RuleSet) => {
                this.reference(s.file, s.name ?? '自定义规则集')
              }, (s: RuleSet): string => s.file)
              ForEach(BUILTIN_FILES, (file: string, i: number) => {
                this.reference(file, FILE_LABELS[i])
              }, (file: string): string => file)
            }
          }.width('100%').backgroundColor($r('app.color.ui_surface')).borderRadius(16)
            .padding({ left: 14, right: 14 })
          HdyField({ label: '域名', textValue: this.domains, multiple: true, hint: 'example.com，一行一个',
            onEdit: (s: string): void => { this.domains = s; } })
          HdyField({ label: '域名后缀', textValue: this.suffixes, multiple: true, hint: 'example.org',
            onEdit: (s: string): void => { this.suffixes = s; } })
          HdyField({ label: '域名关键词', textValue: this.keywords, multiple: true, hint: 'example',
            onEdit: (s: string): void => { this.keywords = s; } })
          HdyField({ label: '域名正则', textValue: this.expressions, multiple: true, hint: 'RE2，一行一个',
            onEdit: (s: string): void => { this.expressions = s; } })
          HdyField({ label: '目标 IP 或 CIDR', textValue: this.cidrs, multiple: true, hint: '192.168.1.0/24',
            onEdit: (s: string): void => { this.cidrs = s; } })
          this.caption('网络和端口 · 同时满足')
          HdyChoice({ options: ['all', 'tcp', 'udp'], labels: ['全部', 'TCP', 'UDP'], choice: this.netKey,
            onPick: (s: string): void => { this.netKey = s; } })
          HdyField({ label: '目标端口', textValue: this.ports, multiple: true, hint: '443, 8000:8090',
            onEdit: (s: string): void => { this.ports = s; } })
          HdyField({ label: '源 IP 或 CIDR', textValue: this.sourceIps, multiple: true, hint: '192.168.1.0/24',
            onEdit: (s: string): void => { this.sourceIps = s; } })
          HdyField({ label: '源端口', textValue: this.sourcePorts, hint: '1024:65535',
            onEdit: (s: string): void => { this.sourcePorts = s; } })
          HdyField({ label: '协议', textValue: this.protocols, hint: 'tls, http, quic',
            onEdit: (s: string): void => { this.protocols = s; } })
        }
        .width('100%')
        .padding({ top: 8, bottom: 18 })
        .alignItems(HorizontalAlign.Start)
      }
      .scrollBar(BarState.Off)
      .layoutWeight(1)
      .align(Alignment.Top)
      if (this.errorText) {
        Text(this.errorText).fontColor($r('app.color.ui_error')).fontSize(14)
      }
      Button(this.enablingSource ? '确认并启用' : '确定')
        .id('hdy-rule-save')
        .width('100%')
        .height(48)
        .fontColor($r('app.color.ui_control'))
        .backgroundColor($r('app.color.ui_accent'))
        .onClick((): void => { this.commit(); })
    }
    .width('100%')
    .height('100%')
    .enabled(!this.checking)
  }
}
