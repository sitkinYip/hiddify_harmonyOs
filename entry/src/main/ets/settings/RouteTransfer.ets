import { common } from '@kit.AbilityKit';
import { uiMaterial } from '@kit.ArkUI';
import core from 'libhiddify.so';
import { nodeMaterial } from '../components/Material';
import { copyProfileText } from '../profiles/ProfileOutput';
import { chooseListFile, saveListFile } from './ListFile';
import { ImportPlan, previewRoutes, applyRoutes, exportRoutes, ruleHost } from './RuleExchange';
import { discardRules, importRules } from './RuleFiles';
import { BUILTIN_LABELS, RouteItem, RULE_ACTION_NAMES, RULE_ACTIONS } from './RouteModel';
import { AppSettings, BUILTIN_ROUTES, RouteRule, RuleSet, validateSettings } from './SettingsStore';

@Component
export struct HdyRouteTransfer {
  @Prop config: AppSettings;
  @Prop selfBundle: string;
  @Prop link: string = '';
  onSave: (data: AppSettings) => Promise<boolean> = async (_data: AppSettings): Promise<boolean> => false;
  onDone: () => void = (): void => {};
  @State private plan: ImportPlan = { items: [], downloads: [] };
  @State private busy: boolean = false;
  @State private errorText: string = '';
  private disposed: boolean = false;
  private readonly surface: uiMaterial.Material | undefined = nodeMaterial();

  aboutToAppear(): void {
    if (this.link) {
      this.read(false, this.link);
    }
  }

  aboutToDisappear(): void {
    this.disposed = true;
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private async read(file: boolean, link: string = ''): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.errorText = '';
    try {
      let text = link;
      if (!text) {
        if (file) {
          const content = await chooseListFile(this.context());
          if (content === undefined) {
            return;
          }
          text = content;
        } else {
          const task: Promise<string[]> = core.readPaste();
          text = (await task)[0] ?? '';
        }
      }
      if (this.disposed) {
        return;
      }
      const plan = await previewRoutes(this.config, text);
      if (!this.disposed) {
        this.getUIContext().animateTo({ duration: 190, curve: Curve.EaseOut }, (): void => {
          this.plan = plan;
        });
      }
    } catch (reason) {
      this.errorText = (reason as Error).message || '无法读取路由规则';
    } finally {
      this.busy = false;
    }
  }

  private async write(file: boolean): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.errorText = '';
    try {
      const text = exportRoutes(this.config, !file);
      if (file) {
        if (!await saveListFile(this.context(), text, 'route_rules.json')) {
          return;
        }
      } else {
        await copyProfileText(text);
      }
      if (!this.disposed) {
        this.getUIContext().getPromptAction().showToast({ message: file ? '路由规则已导出' : '路由规则已复制' });
      }
    } catch (reason) {
      const message = (reason as Error).message;
      this.errorText = message && /安卓版|^请先修复|^链接过长|^导出内容超过/.test(message) ? message : '路由规则导出失败';
    } finally {
      this.busy = false;
    }
  }

  private async apply(append: boolean): Promise<void> {
    if (this.busy || this.disposed) {
      return;
    }
    const context = this.context();
    const staged: RuleSet[] = [];
    let saved = false;
    this.busy = true;
    this.errorText = '';
    try {
      for (const url of this.plan.downloads) {
        const filename = ruleHost(url).slice(0, 80);
        const set = await importRules(context, filename, 'proxy', '', url);
        set.enabled = false;
        staged.push(set);
        if (this.disposed) {
          return;
        }
      }
      const next = applyRoutes(this.config, this.plan, staged, append);
      this.errorText = validateSettings(next, this.selfBundle);
      if (!this.errorText) {
        saved = await this.onSave(next);
        if (!saved) {
          this.errorText = '路由规则未保存，请重试';
        } else if (!this.disposed) {
          this.getUIContext().getPromptAction().showToast({ message: '已导入路由规则' });
          this.onDone();
        }
      }
    } catch (reason) {
      this.errorText = (reason as Error).message || '导入失败';
    } finally {
      if (!saved) {
        await discardRules(context, staged);
      }
      this.busy = false;
    }
  }

  private confirmReplace(): void {
    this.getUIContext().showAlertDialog({
      title: '替换当前路由规则？',
      message: '将覆盖现有规则和排序。文件中缺少的内置规则会恢复默认设置，可能使部分流量直连。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '替换', fontColor: $r('app.color.ui_error'), action: (): void => { this.apply(false); } }
    });
  }

  private description(item: RouteItem): string {
    if (!item.rule) {
      return BUILTIN_LABELS[BUILTIN_ROUTES.indexOf(item.key)] + (item.enabled ? ' · 开启' : ' · 关闭');
    }
    const r = item.rule;
    const details = [RULE_ACTION_NAMES[RULE_ACTIONS.indexOf(r.outbound)]];
    if (!r.enabled) {
      details.push('停用');
    }
    if (r.packageNames?.length) {
      details.push('来源应用 ' + r.packageNames.join('、'));
    }
    if (r.proxyFilter) {
      details.push(r.proxyFilter);
    }
    if (r.network !== 'all') {
      details.push(r.network.toUpperCase());
    }
    const matches = r.domains.concat(r.domainSuffixes, r.domainKeywords, r.ipCidrs, r.ports, r.domainRegexes ?? [],
      r.sourceIPCidrs ?? [], r.sourcePorts ?? [], r.protocols ?? []);
    if (r.ruleSets?.length) {
      details.push(r.ruleSets.length + ' 个规则集');
    }
    return item.name + ' · ' + details.concat(matches).join(' · ');
  }

  @Builder
  actions() {
    Text('导入').fontSize(16).fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_text'))
    Row({ space: 10 }) {
      PasteButton({ icon: PasteIconStyle.LINES, text: PasteDescription.PASTE, buttonType: ButtonType.Capsule })
        .iconSize(18).fontSize(15).textIconSpace(6).id('hdy-rules-paste')
        .fontColor($r('app.color.ui_accent')).iconColor($r('app.color.ui_accent'))
        .backgroundColor($r('app.color.ui_container')).height(48).padding({ left: 18, right: 18 })
        .onClick((_event: ClickEvent, result: PasteButtonOnClickResult): void => {
          if (result === PasteButtonOnClickResult.SUCCESS) {
            this.read(false);
          } else {
            this.errorText = '未获得粘贴授权';
          }
        })
      Button('从文件导入').layoutWeight(1).height(48).id('hdy-rules-import').fontSize(15)
        .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
        .onClick((): void => { this.read(true); })
    }.width('100%')
    Text('导出').fontSize(16).fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_text')).margin({ top: 12 })
    Row({ space: 10 }) {
      Button('复制链接').layoutWeight(1).height(48).id('hdy-rules-copy').fontSize(15)
        .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
        .onClick((): void => { this.write(false); })
      Button('保存文件').layoutWeight(1).height(48).id('hdy-rules-export').fontSize(15)
        .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
        .onClick((): void => { this.write(true); })
    }.width('100%')
    if (this.config.rules.some((rule: RouteRule): boolean => !!rule.packageNames?.length)) {
      Text('导出会包含所选来源应用的包名。').fontSize(14).fontColor($r('app.color.ui_secondary'))
    }
    if (this.config.ruleSets?.length) {
      Text('导出包含完整规则集地址，分享前请检查访问令牌。本地文件只保存引用，换设备后无法读取。')
        .fontSize(14).fontColor($r('app.color.ui_secondary'))
    }
  }

  @Builder
  preview() {
    Text('导入 ' + this.plan.items.length + ' 条规则').fontSize(17).fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.ui_text'))
    if (this.plan.items.some((item: RouteItem): boolean => !!item.rule?.packageNames?.length)) {
      Text('含来源应用的规则导入后会停用。请在路由列表打开开关，核对本机应用后再启用。')
        .fontSize(14).lineHeight(20).fontColor($r('app.color.ui_secondary'))
    }
    Column({ space: 10 }) {
      ForEach(this.plan.items, (item: RouteItem) => {
        Text(this.description(item)).width('100%').fontSize(15).fontColor($r('app.color.ui_text'))
          .maxLines(5).textOverflow({ overflow: TextOverflow.Ellipsis })
      }, (item: RouteItem): string => item.key)
    }.width('100%').padding(16).borderRadius(18)
    .backgroundColor(this.surface ? Color.Transparent : $r('app.color.ui_surface')).systemMaterial(this.surface)
    if (this.plan.downloads.length) {
      Text('确认后将下载 ' + this.plan.downloads.length + ' 个规则集，可能直连以下主机')
        .fontSize(14).fontColor($r('app.color.ui_secondary'))
      ForEach(this.plan.downloads, (address: string, index: number) => {
        Text((index + 1) + '. ' + ruleHost(address)).fontSize(14).fontColor($r('app.color.ui_text'))
      }, (_address: string, index: number): string => index.toString())
    }
    if (this.plan.items.some((item: RouteItem): boolean => !!item.rule)) {
      Button('仅添加自定义规则到顶部').id('hdy-rules-append').width('100%').height(48).fontSize(16)
        .fontColor($r('app.color.ui_control')).backgroundColor($r('app.color.ui_accent'))
        .onClick((): void => { this.apply(true); })
    }
    Button('替换全部规则').id('hdy-rules-replace').width('100%').height(48).fontSize(16)
      .fontColor($r('app.color.ui_error')).backgroundColor($r('app.color.ui_container'))
      .onClick((): void => this.confirmReplace())
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        if (this.plan.items.length) {
          this.preview()
        } else if (!this.busy) {
          this.actions()
        }
        if (this.busy) {
          LoadingProgress().width(36).height(36).color($r('app.color.ui_accent'))
        }
        if (this.errorText) {
          Text(this.errorText).fontSize(14).fontColor($r('app.color.ui_error'))
        }
      }.width('100%').alignItems(HorizontalAlign.Start).padding({ top: 12, bottom: 20 }).enabled(!this.busy)
    }.width('100%').height('100%').align(Alignment.TopStart).scrollBar(BarState.Off)
  }
}
