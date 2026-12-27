import { common } from '@kit.AbilityKit';
import { AppSettings, RuleSet, copySettings, validTarget, referenceRevision, routingKeys } from './SettingsStore';
import { HdyChoice, HdyField, HdySetting, EGRESS, EGRESS_NAMES } from './SettingsWidgets';
import { discardRules, importRules, pickRuleFile } from './RuleFiles';

@Component
export struct HdyRuleSetsEditor {
  @Prop config: AppSettings;
  onSave: (data: AppSettings) => Promise<boolean> = async (): Promise<boolean> => false;
  @State private editing: boolean = false;
  @State private target: string = '';
  @State private name: string = '';
  @State private address: string = '';
  @State private local: boolean = false;
  @State private uri: string = '';
  @State private action: string = 'direct';
  @State private busy: boolean = false;
  @State private error: string = '';
  private gone: boolean = false;

  aboutToDisappear(): void {
    this.gone = true;
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private edit(rule?: RuleSet): void {
    this.error = '';
    this.target = rule?.file ?? '';
    this.name = rule?.name ?? '';
    this.address = rule?.url ?? '';
    this.local = !!rule && !rule.url;
    this.uri = '';
    this.action = rule?.outbound ?? 'direct';
    this.editing = true;
  }

  private async chooseFile(): Promise<void> {
    this.error = '';
    this.busy = true;
    try {
      const file = await pickRuleFile(this.context());
      if (file && !this.gone) {
        this.uri = file;
        if (!this.name) {
          this.name = decodeURIComponent(file.split('/').pop() ?? '').replace(/\.(json|srs)$/i, '').slice(0, 80);
        }
      }
    } catch {
      this.error = '无法读取所选文件';
    } finally {
      this.busy = false;
    }
  }

  private async change(file: string, operation: string): Promise<void> {
    if (this.busy || this.gone) {
      return;
    }
    const next = copySettings(this.config);
    const sets = next.ruleSets ?? [];
    const index = sets.findIndex((s: RuleSet): boolean => s.file === file);
    const old = sets[index];
    if (file && !old) {
      this.error = '规则集已变更，请重新选择';
      return;
    }
    this.error = '';
    const ctx = this.context();
    this.busy = true;
    let staged: RuleSet | undefined;
    try {
      if (operation === 'save' || operation === 'refresh') {
        const refresh = operation === 'refresh';
        const name = refresh ? old.name ?? '' : this.name.trim();
        const outbound = refresh ? old.outbound : this.action;
        const url = refresh ? old.url ?? '' : (this.local ? '' : this.address.trim());
        const uri = !refresh && this.local ? this.uri : '';
        if (!name || name.length > 80) {
          throw new Error('请填写规则集名称，最多 80 个字符');
        }
        if (!refresh && old && !uri && (old.url ?? '') === url && this.local === !old.url) {
          old.name = name;
          old.outbound = outbound;
        } else {
          if (!uri && !validTarget(url)) {
            throw new Error(this.local && !refresh ? '请选择规则集文件' : '请输入 HTTPS 规则集地址');
          }
          staged = await importRules(ctx, name, outbound, uri, url);
          staged.enabled = old?.enabled ?? true;
          if (old) {
            referenceRevision(next, old.file, staged.file);
            sets[index] = staged;
          } else {
            sets.push(staged);
            next.ruleOrder?.unshift('set:' + staged.file);
          }
        }
      } else if (operation === 'toggle') {
        old.enabled = !old.enabled;
      } else if (operation === 'delete') {
        if (next.rules.some(rule => rule.ruleSets?.includes(file))) {
          throw new Error('请先在引用此规则集的规则中取消勾选');
        }
        next.ruleOrder = next.ruleOrder?.filter((key: string): boolean => key !== 'set:' + file);
        sets.splice(index, 1);
      } else {
        const destination = operation === 'up' ? index - 1 : index + 1;
        if (destination < 0 || destination >= sets.length) {
          return;
        }
        if (next.ruleOrder) {
          const order = routingKeys(next);
          const a = order.indexOf('set:' + file);
          const b = order.indexOf('set:' + sets[destination].file);
          order[a] = order[b];
          order[b] = 'set:' + file;
          next.ruleOrder = order;
        }
        sets.splice(index, 1);
        sets.splice(destination, 0, old);
      }
      next.ruleSets = sets;
      if (this.gone || !await this.onSave(next)) {
        return;
      }
      staged = undefined;
      this.editing = false;
      this.address = '';
      this.uri = '';
      if (operation === 'refresh' && !this.gone) {
        this.getUIContext().getPromptAction().showToast({ message: '规则集已更新' });
      }
    } catch (reason) {
      this.error = (reason as Error).message || '无法保存规则集';
    } finally {
      if (staged) {
        await discardRules(ctx, [staged]);
      }
      this.busy = false;
    }
  }

  private remove(rule: RuleSet): void {
    this.getUIContext().showAlertDialog({
      title: '删除规则集？', message: rule.name ?? '',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '删除', fontColor: $r('app.color.ui_error'),
        action: (): void => { this.change(rule.file, 'delete'); } }
    });
  }

  @Builder
  item(set: RuleSet, index: number) {
    Row({ space: 4 }) {
      HdySetting({ label: set.name ?? '', icon: $r('sys.symbol.doc_text'),
        summary: EGRESS_NAMES[EGRESS.indexOf(set.outbound)] + ' · ' + (set.url ? '远程' : '本地') +
          (set.updatedAt ? ' · ' + new Date(set.updatedAt).toLocaleDateString() : ''),
        switchRow: true, checked: set.enabled,
        onSwitch: (): void => { this.change(set.file, 'toggle'); } }).layoutWeight(1)
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.more')).fontSize('21vp').fontColor([$r('app.color.ui_text')])
      }
      .width(44).height(44).backgroundColor(Color.Transparent).accessibilityText('规则集操作')
      .id('hdy-set-menu-' + index)
      .bindMenu([
        { value: '编辑', action: (): void => this.edit(set) },
        { value: '更新', enabled: !!set.url, action: (): void => { this.change(set.file, 'refresh'); } },
        { value: '上移', enabled: index > 0, action: (): void => { this.change(set.file, 'up'); } },
        { value: '下移', enabled: index + 1 < (this.config.ruleSets?.length ?? 0),
          action: (): void => { this.change(set.file, 'down'); } },
        { value: '删除', action: (): void => this.remove(set) }
      ])
    }
    .width('100%')
  }

  @Builder
  editor() {
    HdyField({ label: '名称', textValue: this.name, hint: '规则集名称', onEdit: (v: string): void => { this.name = v; } })
    HdyChoice({ options: ['remote', 'local'], labels: ['远程地址', '本地文件'], choice: this.local ? 'local' : 'remote',
      onPick: (v: string): void => { this.local = v === 'local'; } })
    if (this.local) {
      Button(this.uri ? '已选择文件，重新选择' : (this.target ? '更换文件' : '选择文件'))
        .id('hdy-set-file').width('100%').height(46)
        .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_container'))
        .onClick((): void => { this.chooseFile(); })
    } else {
      HdyField({ label: '规则集地址', textValue: this.address, hint: 'https://example.com/rules.srs',
        onEdit: (v: string): void => { this.address = v; } })
    }
    Text('匹配时出站').fontColor($r('app.color.ui_secondary')).fontSize(14)
    HdyChoice({ options: EGRESS, labels: EGRESS_NAMES, choice: this.action,
      onPick: (v: string): void => { this.action = v; } })
    Row({ space: 12 }) {
      Button('取消').height(48).layoutWeight(1).fontColor($r('app.color.ui_accent'))
        .backgroundColor($r('app.color.ui_container')).onClick((): void => { this.editing = false; })
      Button('保存').height(48).layoutWeight(1).id('hdy-set-save').fontColor($r('app.color.ui_control'))
        .backgroundColor($r('app.color.ui_accent')).onClick((): void => { this.change(this.target, 'save'); })
    }
  }

  build() {
    Column({ space: 12 }) {
      if (this.editing) {
        this.editor()
      } else {
        Text('按列表顺序匹配，在手动规则之后、内置规则之前生效。')
          .fontSize(14).fontColor($r('app.color.ui_secondary'))
        ForEach(this.config.ruleSets ?? [], (set: RuleSet, i: number) => {
          this.item(set, i)
        }, (set: RuleSet, i: number): string =>
          i + set.file + set.name + set.outbound + (set.enabled ? '1' : '0') + this.config.ruleSets?.length)
        Button('添加规则集').id('hdy-set-add').width('100%').height(48).enabled((this.config.ruleSets?.length ?? 0) < 16)
          .fontColor($r('app.color.ui_control')).backgroundColor($r('app.color.ui_accent'))
          .onClick((): void => this.edit())
      }
      if (this.busy) {
        LoadingProgress().width(28).height(28).color($r('app.color.ui_accent')).alignSelf(ItemAlign.Center)
      }
      if (this.error) {
        Text(this.error).fontSize(14).fontColor($r('app.color.ui_error'))
      }
    }
    .width('100%').alignItems(HorizontalAlign.Start).enabled(!this.busy).padding({ top: 10 })
  }
}
