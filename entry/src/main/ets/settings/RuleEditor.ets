import { RouteRule, RuleSet, BUILTIN_FILES, splitEntries, validateRule } from './SettingsStore';
import { GROUP_MODES, FILE_LABELS, RULE_ACTIONS, RULE_ACTION_NAMES, proxyExpression,
  parseProxyExpression, ruleMatches } from './RouteModel';
import { util } from '@kit.ArkTS';
import core from 'libhiddify.so';
import { HdyChoice, HdyField } from './SettingsWidgets';

@Component
export struct HdyRuleEditor {
  @Prop initial: RouteRule;
  @Prop sets: RuleSet[] = [];
  @Prop nodes: string[] = [];
  @Prop chained: boolean = false;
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
    const entry = parseProxyExpression(this.initial.proxyFilter ?? '');
    this.mode = entry.mode;
    this.filter = entry.text;
    this.schedule();
  }

  aboutToDisappear(): void {
    this.disposed = true;
    clearTimeout(this.timer);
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
        this.preview = this.chained ? '安全链已启用，使用主代理' : (members.length ?
          '匹配 ' + members.length + ' 个节点 · ' + this.nodes[members[0]] : '没有匹配节点，使用主代理');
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

  private async commit(): Promise<void> {
    const candidate: RouteRule = {
      id: this.initial.id, enabled: this.initial.enabled, name: this.ruleName.trim(),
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
    this.errorText = validateRule(candidate);
    if (!this.errorText && this.mode !== 'all' && candidate.outbound === 'proxy' && !candidate.proxyFilter) {
      this.errorText = '请填写要匹配的节点名称或表达式';
    }
    if (!this.errorText && candidate.proxyFilter) {
      this.checking = true;
      try {
        await ruleMatches(candidate.proxyFilter, []);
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
    if (!this.errorText && !this.disposed) {
      this.onCommit(candidate);
    }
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
          HdyChoice({ options: RULE_ACTIONS, labels: RULE_ACTION_NAMES, choice: this.actionKey,
            onPick: (s: string): void => { this.actionKey = s; this.schedule(); } })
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
      Button('确定')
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
