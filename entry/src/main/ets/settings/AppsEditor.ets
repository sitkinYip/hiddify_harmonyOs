import { common } from '@kit.AbilityKit';
import { AppLists, AppSettings, currentApps, defaultSettings, validateApps } from './SettingsStore';
import { addApps, appList, appListIssue, appLists, applyAppLists, pickMode, toggleApp } from './AppRouting';
import { HdyAppListSheet } from './AppListSheet';
import { HdyChoice, APP_MODES, APP_NAMES } from './SettingsWidgets';
import { AppEntry, AppCatalog, CatalogStore, emptyCatalog } from './AppCatalog';
import { appInputs, findApps, resolveApps } from './AppLookup';
import { RoutingIcon } from './RoutingIcon';
import { HdyCustomApps } from './CustomApps';
import { appMark } from './AppMarks';

// bm also lists internal services. Surface recognizable apps first, keeping
// the localized order within each group. No remote lookup.
function organizedApps(entries: AppEntry[]): AppEntry[] {
  const marked: AppEntry[] = [];
  const others: AppEntry[] = [];
  for (const app of entries) {
    if (app.iconData || appMark(app.label, app.bundleName)) {
      marked.push(app);
    } else {
      others.push(app);
    }
  }
  return marked.concat(others);
}

class AppRows implements IDataSource {
  private entries: AppEntry[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.entries.length;
  }

  getData(index: number): AppEntry {
    return this.entries[index];
  }

  replace(entries: AppEntry[]): void {
    this.entries = entries;
    this.listeners.forEach((listener: DataChangeListener): void => listener.onDataReloaded());
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    this.listeners.push(listener);
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((item: DataChangeListener): boolean => item !== listener);
  }
}

@Component
export struct HdyAppsEditor {
  @Prop config: AppSettings;
  @Prop selfBundle: string;
  onCommit: (data: AppSettings) => void = (_data: AppSettings): void => {};
  @State private mode: string = 'all';
  @State private names: string[] = [];
  @State private lists: AppLists = appLists(defaultSettings());
  @State private listSheet: boolean = false;
  @State private transfer: boolean = false;
  @State private query: string = '';
  @State private manual: boolean = false;
  @State private draft: string = '';
  @State private resolving: string = '';
  @State private errorText: string = '';
  @State private count: number = 0;
  @State private total: number = 0;
  @State private catalogVersion: number = 0;
  @State private selectedOnly: boolean = false;
  @State private loading: boolean = false;
  private catalog: AppCatalog = emptyCatalog();
  @State private custom: AppEntry[] = [];
  @State private managing: boolean = false;
  private initialValue: string = '';
  private rows: AppRows = new AppRows();
  private list: Scroller = new Scroller();
  private store?: CatalogStore;
  private alive: boolean = false;

  aboutToAppear(): void {
    this.alive = true;
    this.mode = this.config.appMode;
    this.lists = appLists(this.config);
    this.names = this.mode === 'all' ? [] : currentApps(this.lists);
    this.store = new CatalogStore(this.getUIContext().getHostContext() as common.UIAbilityContext);
    this.load(false);
  }

  aboutToDisappear(): void {
    this.alive = false;
    if (!this.loading) {
      this.store?.close();
    }
    this.draft = '';
  }

  private async load(choose: boolean): Promise<void> {
    if (this.loading || !this.store) {
      return;
    }
    this.loading = true;
    this.errorText = '';
    try {
      if (!choose) {
        try {
          this.custom = await this.store.listCustom();
        } catch {
          this.errorText = '无法读取自定义应用';
        }
      }
      const result = choose ? await this.store.choose() : await this.store.load();
      if (result && this.alive) {
        this.catalog = { updated: result.updated, apps: organizedApps(result.apps) };
        this.catalogVersion++;
        this.total = result.apps.length;
      }
    } catch {
      if (this.alive) {
        this.errorText = choose ? '无法导入，请使用 bm 导出的 JSON 清单' : '未能读取应用清单，请重新导入';
      }
    } finally {
      if (this.alive) {
        this.loading = false;
        this.update();
      } else {
        await this.store?.close();
      }
    }
  }

  private removeCatalog(): void {
    this.getUIContext().showAlertDialog({
      title: '移除本机清单？', message: '已勾选的包名和分流设置会保留。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '移除', fontColor: $r('app.color.ui_error'), action: (): void => {
        this.store?.clear().then((): void => {
          this.catalog = emptyCatalog();
          this.catalogVersion++;
          this.total = 0;
          this.update();
        }).catch((): void => { this.errorText = '无法移除清单'; });
      } }
    });
  }

  private update(): void {
    this.resolving = '';
    const results = findApps(this.catalog.apps, this.names, this.query, this.selectedOnly, this.custom);
    if (!this.query.trim()) {
      const chosen = new Set<string>(appList(this.lists).selected);
      const picked = new Set<string>(this.names);
      const removed = new Set<string>(appList(this.lists).deselected);
      const priority = (id: string): number => chosen.has(id) ? 0 : (picked.has(id) ? 1 : (removed.has(id) ? 2 : 3));
      results.sort((a: AppEntry, b: AppEntry): number => priority(a.bundleName) - priority(b.bundleName));
    }
    this.rows.replace(results);
    this.count = results.length;
  }

  private resetFilter(): void {
    if (this.count > 0) {
      this.list.scrollEdge(Edge.Top);
    }
    this.update();
  }

  private changeMode(mode: string): void {
    if (mode === this.mode) {
      return;
    }
    this.getUIContext().animateTo({ duration: 190, curve: Curve.EaseOut }, (): void => {
      this.mode = mode;
      this.query = '';
      this.manual = false;
      this.draft = '';
      this.selectedOnly = false;
      this.useLists(pickMode(this.lists, mode));
    });
  }

  private useLists(next: AppLists, refresh: boolean = true): void {
    this.errorText = appListIssue(next, this.selfBundle);
    if (this.errorText) {
      return;
    }
    this.lists = next;
    this.names = this.mode === 'all' ? [] : currentApps(next);
    if (refresh) {
      this.update();
    }
  }

  private showListSheet(transfer: boolean): void {
    this.transfer = transfer;
    this.listSheet = true;
    this.managing = true;
  }

  private changeName(id: string): void {
    if (this.resolving) {
      this.draft = appInputs(this.draft).map((value: string): string =>
        value === this.resolving ? id : value).join('\n');
      this.update();
      this.add();
      return;
    }
    this.useLists(toggleApp(this.lists, id),
      this.selectedOnly || !this.catalog.apps.some((app: AppEntry): boolean => app.bundleName === id));
  }

  private add(): void {
    const result = resolveApps(this.catalog.apps, this.draft, this.custom);
    if (result.candidates.length) {
      this.errorText = '';
      this.resolving = result.unresolved;
      if (this.count > 0) {
        this.list.scrollEdge(Edge.Top);
      }
      this.rows.replace(result.candidates);
      this.count = result.candidates.length;
      return;
    }
    if (!result.bundles.length) {
      const label = Array.from(result.unresolved).slice(0, 20).join('');
      this.errorText = label ? '未找到「' + label + '」，请填写包名或新增自定义应用' : '请输入应用名或包名';
      return;
    }
    this.useLists(addApps(this.lists, result.bundles), false);
    if (!this.errorText) {
      this.query = '';
      this.draft = '';
      this.manual = false;
      this.update();
    }
  }

  private commit(): void {
    if (this.mode !== 'all' && this.manual && this.draft.trim()) {
      this.add();
      if (this.errorText || this.resolving) {
        return;
      }
    }
    if (this.mode !== 'all' && !this.names.length) {
      this.getUIContext().showAlertDialog({
        title: '停用分应用路由？',
        message: '当前名单为空。停用后所有应用使用 VPN，两种模式的名单分别保留。',
        primaryButton: { value: '取消', action: (): void => {} },
        secondaryButton: { value: '停用并保存', action: (): void => {
          this.onCommit(applyAppLists(this.config, this.lists, false));
        } }
      });
      return;
    }
    this.errorText = validateApps(this.mode, this.names, this.selfBundle);
    if (this.errorText) {
      return;
    }
    this.onCommit(applyAppLists(this.config, this.lists, this.mode !== 'all'));
  }

  private manage(input: string = ''): void {
    this.initialValue = input.trim();
    this.errorText = '';
    this.listSheet = false;
    this.managing = true;
  }

  private async changeCustom(app: AppEntry, remove: boolean): Promise<string> {
    if (!this.store || this.loading) {
      return '清单加载中，请稍后重试';
    }
    this.loading = true;
    try {
      if (remove) {
        await this.store.deleteCustom(app.bundleName);
      } else {
        await this.store.saveCustom(app);
      }
      if (this.alive) {
        const rest = this.custom.filter((item: AppEntry): boolean => item.bundleName !== app.bundleName);
        this.custom = remove ? rest : [app].concat(rest);
        this.catalogVersion++;
        this.query = remove ? '' : app.bundleName;
        this.selectedOnly = false;
        this.resetFilter();
      }
      return '';
    } catch (e) {
      return (e as Error).message === '最多保存 500 个自定义应用' ? (e as Error).message :
        (remove ? '删除失败，请重试' : '保存失败，请重试');
    } finally {
      if (this.alive) {
        this.loading = false;
      } else {
        await this.store?.close();
      }
    }
  }

  @Builder
  listTools() {
    HdyAppListSheet({
      lists: this.lists, selfBundle: this.selfBundle, transfer: this.transfer,
      installed: (): AppEntry[] => this.catalog.apps,
      publish: (next: AppLists): void => {
        this.query = '';
        this.selectedOnly = false;
        this.useLists(next);
      },
      onClose: (): void => { this.managing = false; }
    })
  }

  @Builder
  appSheet() {
    if (this.listSheet) {
      this.listTools()
    } else {
      this.personalApps()
    }
  }

  @Builder
  personalApps() {
    HdyCustomApps({
      saved: $custom, installed: this.catalog.apps, selfBundle: this.selfBundle, initial: this.initialValue,
      onChangeRecord: (app: AppEntry, remove: boolean): Promise<string> => this.changeCustom(app, remove),
      onClose: (): void => { this.managing = false; }
    })
  }

  @Builder
  catalogMenu() {
    Menu() {
      MenuItem({ content: '名单导入、导出与清空' }).id('hdy-apps-transfer')
        .enabled(!this.loading).onClick((): void => this.showListSheet(true))
      MenuItem({ content: '地区推荐' }).id('hdy-apps-suggestions')
        .enabled(!this.loading).onClick((): void => this.showListSheet(false))
      MenuItem({ content: '自定义应用' })
        .id('hdy-apps-custom')
        .enabled(!this.loading)
        .onClick((): void => this.manage(this.query))
      MenuItem({ content: '导入应用清单' })
        .onClick((): void => { this.load(true); })
      MenuItem({ content: this.manual ? '收起手动添加' : '按应用名或包名添加' })
        .id('hdy-apps-manual')
        .onClick((): void => {
          this.errorText = '';
          this.manual = !this.manual;
        })
      if (this.total) {
        MenuItem({ content: '移除本机清单' }).onClick((): void => this.removeCatalog())
      }
    }
  }

  @Builder
  appTools() {
    Row({ space: 4 }) {
      Search({ value: this.query, placeholder: '搜索应用名或包名' })
        .id('hdy-apps-search')
        .height(44)
        .layoutWeight(1)
        .backgroundColor($r('app.color.ui_surface'))
        .onChange((value: string): void => {
          this.query = value;
          this.resetFilter();
        })
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.more')).fontSize('22vp').fontColor([$r('app.color.ui_text')])
      }
      .id('hdy-apps-menu')
      .backgroundColor(Color.Transparent)
      .accessibilityText('管理应用清单')
      .width(44).height(44)
      .bindMenu(this.catalogMenu)
    }
    .width('100%')
    if (this.manual) {
      Row({ space: 8 }) {
        TextArea({ text: this.draft, placeholder: '应用名或包名，每行一个' })
          .barState(BarState.Off)
          .layoutWeight(1)
          .id('hdy-apps-input')
          .enableAutoFill(false)
          .fontSize(15)
          .backgroundColor($r('app.color.ui_surface'))
          .padding(12)
          .constraintSize({ minHeight: 52, maxHeight: 100 })
          .borderRadius(14)
          .onChange((value: string): void => {
            this.draft = value;
            this.errorText = '';
          })
        Button('添加')
          .id('hdy-apps-add')
          .height(44).fontSize(15).padding({ left: 16, right: 16 })
          .backgroundColor($r('app.color.ui_container'))
          .fontColor($r('app.color.ui_accent'))
          .enabled(!this.loading && this.draft.trim().length > 0)
          .onClick((): void => this.add())
      }
    }
    Row({ space: 8 }) {
      Text('已选 ' + this.names.length)
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.ui_secondary'))
        .layoutWeight(1)
      Button(this.lists.source ? '推荐 · ' + this.lists.recommended.length : '地区推荐')
        .id('hdy-apps-auto').height(44).fontSize(14).padding({ left: 10, right: 10 })
        .fontColor($r('app.color.ui_accent'))
        .backgroundColor(this.lists.source ? $r('app.color.ui_container') : Color.Transparent)
        .enabled(!this.loading).onClick((): void => this.showListSheet(false))
      Button(this.selectedOnly ? '显示全部' : '只看已选')
        .id('hdy-apps-selected')
        .fontSize(14)
        .height(44).padding({ left: 12, right: 12 })
        .fontColor($r('app.color.ui_accent'))
        .backgroundColor(this.selectedOnly ? $r('app.color.ui_container') : Color.Transparent)
        .onClick((): void => {
          this.selectedOnly = !this.selectedOnly;
          this.resetFilter();
        })
    }
    .width('100%')
    .padding({ left: 4 })
    if (!this.total && !this.loading) {
      Text('内置常用应用，未核实安装状态')
        .fontSize(13)
        .fontColor($r('app.color.ui_secondary'))
        .width('100%')
        .padding({ left: 4 })
    }
  }

  @Builder
  appRow(item: AppEntry, index: number) {
    Row({ space: 12 }) {
      RoutingIcon({ app: item, ordinal: index })
      Column({ space: 4 }) {
        Text(item.label)
          .fontColor($r('app.color.ui_text'))
          .fontSize(16)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (item.label !== item.bundleName) {
          Text(item.bundleName)
            .fontColor($r('app.color.ui_secondary'))
            .fontSize(12)
            .maxLines(this.resolving ? 8 : 1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      if (!this.resolving) {
        if (appList(this.lists).deselected.includes(item.bundleName)) {
          Text('已排除').fontSize(12).fontColor($r('app.color.ui_secondary'))
        } else if (this.lists.recommended.includes(item.bundleName) &&
          !appList(this.lists).selected.includes(item.bundleName)) {
          Text('自动').fontSize(12).fontColor($r('app.color.ui_accent'))
        }
        Checkbox()
          .select(this.names.includes(item.bundleName))
          .selectedColor($r('app.color.ui_accent'))
          .hitTestBehavior(HitTestMode.None)
          .focusable(false)
          .accessibilityLevel('no')
      }
    }
    .id('hdy-app-row-' + index)
    .width('100%')
    .padding({ left: 6, right: 2, top: 10, bottom: 10 })
    .constraintSize({ minHeight: 66 })
    .borderRadius(14)
    .backgroundColor(this.names.includes(item.bundleName) ? $r('app.color.ui_selected') : Color.Transparent)
    .animation({ duration: 170, curve: Curve.EaseOut })
    .accessibilityGroup(true)
    .accessibilitySelected(this.names.includes(item.bundleName))
    .accessibilityText((appList(this.lists).deselected.includes(item.bundleName) ? '已排除，' :
      (this.names.includes(item.bundleName) ? '已选，' : '')) + item.label + '，' + item.bundleName)
    .onClick((): void => this.changeName(item.bundleName))
  }

  @Builder
  emptyList() {
    Column({ space: 12 }) {
      if (this.loading) {
        LoadingProgress().width(32).height(32).color($r('app.color.ui_accent'))
      } else {
        Text(this.query.trim().length > 0 ? '没有匹配的应用' : '尚未勾选应用')
          .fontSize(15).fontColor($r('app.color.ui_secondary'))
        if (!this.manual && !this.selectedOnly && this.query.trim()) {
          Button('新增自定义应用')
            .id('hdy-apps-add-query')
            .height(44).fontSize(15).padding({ left: 16, right: 16 })
            .fontColor($r('app.color.ui_accent'))
            .backgroundColor($r('app.color.ui_container'))
            .onClick((): void => this.manage(this.query))
        }
      }
    }
    .width('100%')
    .padding({ left: 14, right: 14 })
    .justifyContent(FlexAlign.Center)
    .layoutWeight(1)
  }

  build() {
    Column({ space: 8 }) {
      HdyChoice({
        options: APP_MODES, labels: APP_NAMES, choice: this.mode,
        onPick: (mode: string): void => this.changeMode(mode)
      })
      if (this.mode !== 'all') {
        if (this.resolving) {
          Row({ space: 8 }) {
            Text('请选择「' + this.resolving + '」的包名')
              .fontColor($r('app.color.ui_text')).layoutWeight(1)
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            Button('取消')
              .id('hdy-apps-cancel-choice')
              .height(44).fontSize(15).padding({ left: 12, right: 12 })
              .backgroundColor(Color.Transparent)
              .fontColor($r('app.color.ui_accent'))
              .onClick((): void => this.update())
          }
          .width('100%')
        } else {
          this.appTools()
        }
        if (this.count > 0) {
          List({ scroller: this.list }) {
            LazyForEach(this.rows, (item: AppEntry, index: number) => {
              ListItem() {
                this.appRow(item, index)
              }
            }, (app: AppEntry, index: number): string =>
              this.catalogVersion + ':' + index + ':' + app.bundleName + ':' + app.label)
          }
          .id('hdy-apps-list')
          .scrollBar(BarState.Off)
          .width('100%')
          .layoutWeight(1)
          .cachedCount(4)
        } else {
          this.emptyList()
        }
      } else {
        Text('所有应用都使用 VPN')
          .fontColor($r('app.color.ui_secondary'))
          .fontSize(14)
          .margin({ top: 12 })
        if (currentApps(this.lists).length) {
          Button('恢复「' + (this.lists.mode === 'include' ? '仅代理' : '绕过') + '」 · ' +
            currentApps(this.lists).length).id('hdy-apps-resume').height(46).fontSize(15)
            .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_container'))
            .onClick((): void => this.changeMode(this.lists.mode))
        }
        Row().layoutWeight(1)
      }
      if (this.errorText.length > 0) {
        Text(this.errorText).fontSize(14).fontColor($r('app.color.ui_error'))
      }
      Button('确定')
        .id('hdy-apps-save')
        .enabled(this.mode === 'all' || (!this.resolving && !this.loading))
        .width('100%')
        .height(48)
        .fontColor($r('app.color.ui_control'))
        .backgroundColor($r('app.color.ui_accent'))
        .onClick((): void => this.commit())
    }
    .height('100%')
    .width('100%')
    .bindSheet($$this.managing, this.appSheet, {
      height: this.listSheet ? SheetSize.MEDIUM : SheetSize.LARGE,
      detents: this.listSheet ? [SheetSize.MEDIUM, SheetSize.LARGE] : [SheetSize.LARGE],
      preferType: SheetType.BOTTOM,
      showClose: false,
      maskColor: $r('app.color.ui_modal_mask'),
      dragBar: true,
      backgroundColor: $r('app.color.ui_background')
    })
  }
}
