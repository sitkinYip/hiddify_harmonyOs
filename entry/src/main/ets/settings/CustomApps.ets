import { AppEntry, validateCustom } from './AppCatalog';
import { lookupApp } from './AppLookup';
import { RoutingIcon } from './RoutingIcon';

@Component
export struct HdyCustomApps {
  @Link saved: AppEntry[];
  installed: AppEntry[] = [];
  selfBundle: string = '';
  initial: string = '';
  onChangeRecord: (app: AppEntry, remove: boolean) => Promise<string> =
    async (_app: AppEntry, _remove: boolean): Promise<string> => '无法保存';
  onClose: () => void = (): void => {};
  @State private label: string = '';
  @State private bundle: string = '';
  @State private candidates: AppEntry[] = [];
  @State private message: string = '';
  @State private busy: boolean = false;
  private active: boolean = false;

  aboutToAppear(): void {
    this.active = true;
    if (this.initial) {
      this.label = this.initial;
      this.match(false);
    }
  }

  aboutToDisappear(): void {
    this.active = false;
  }

  private clearStatus(): void {
    this.message = '';
    this.candidates = [];
  }

  private use(app: AppEntry): void {
    this.clearStatus();
    this.label = app.label;
    this.bundle = app.bundleName;
    this.getUIContext().getFocusController().clearFocus();
  }

  private match(showError: boolean): boolean {
    this.clearStatus();
    const id = this.bundle.trim();
    const label = this.label.trim();
    const matches = lookupApp(this.installed, this.saved, id || label);
    if (!matches.length) {
      if (showError) {
        this.message = id ? '请检查包名' : (label ? '未找到应用，请补充完整包名' : '请输入应用名或包名');
      }
      return false;
    }
    if (matches.length > 1) {
      this.candidates = matches;
      this.getUIContext().getFocusController().clearFocus();
      return false;
    }
    const app = matches[0];
    this.bundle = app.bundleName;
    this.label = id && label ? label : app.label;
    return true;
  }

  private existing(): boolean {
    return this.saved.some((item: AppEntry): boolean => item.bundleName === this.bundle.trim());
  }

  private save(): void {
    if (this.busy || ((!this.bundle.trim() || !this.label.trim()) && !this.match(true))) {
      return;
    }
    const app: AppEntry = { label: this.label.trim(), bundleName: this.bundle.trim() };
    this.message = validateCustom(app, this.selfBundle);
    if (!this.message) {
      this.write(app, false);
    }
  }

  private remove(app: AppEntry): void {
    this.getUIContext().showAlertDialog({
      title: '删除「' + app.label + '」？',
      message: '仅删除自定义记录，已选的包名和代理规则会保留。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '删除', fontColor: $r('app.color.ui_error'),
        action: (): void => { this.write(app, true); } }
    });
  }

  private async write(app: AppEntry, remove: boolean): Promise<void> {
    if (this.busy || !this.active) {
      return;
    }
    this.busy = true;
    this.getUIContext().getFocusController().clearFocus();
    const result = await this.onChangeRecord(app, remove);
    if (!this.active) {
      return;
    }
    this.busy = false;
    this.clearStatus();
    if (result) {
      this.message = result;
    } else {
      if (!remove || this.bundle.trim() === app.bundleName) {
        this.label = '';
        this.bundle = '';
      }
      try {
        this.getUIContext().getPromptAction().showToast({ message: remove ? '已删除' : '已保存' });
      } catch {
        // The list already reflects the write if the host window is leaving.
      }
    }
  }

  private withIcon(app: AppEntry): AppEntry {
    const source = this.installed.find((item: AppEntry): boolean => item.bundleName === app.bundleName);
    return { label: app.label, bundleName: app.bundleName, iconData: source?.iconData };
  }

  @Builder
  record(app: AppEntry, index: number, candidate: boolean) {
    Row({ space: 8 }) {
      Row({ space: 12 }) {
        RoutingIcon({ app: this.withIcon(app), ordinal: index })
        Column({ space: 4 }) {
          Text(app.label)
            .fontColor($r('app.color.ui_text'))
            .fontSize(16)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (app.label !== app.bundleName) {
            Text(app.bundleName)
              .fontColor($r('app.color.ui_secondary'))
              .fontSize(12)
              .wordBreak(WordBreak.BREAK_ALL)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .layoutWeight(1)
      .constraintSize({ minHeight: 60 })
      .id((candidate ? 'hdy-custom-pick-' : 'hdy-custom-edit-') + index)
      .accessibilityGroup(true)
      .accessibilityText((candidate ? '选择' : '编辑') + app.label + '，' + app.bundleName)
      .onClick((): void => this.use(app))
      if (!candidate) {
        Button('删除')
          .id('hdy-custom-delete-' + index)
          .fontSize(14)
          .fontColor($r('app.color.ui_error'))
          .backgroundColor(Color.Transparent)
          .height(44)
          .accessibilityText('删除' + app.label)
          .onClick((): void => this.remove(app))
      }
    }
    .width('100%')
    .padding({ top: 4, bottom: 4 })
  }

  build() {
    Column({ space: 12 }) {
      Row() {
        Text('自定义应用')
          .fontSize(21)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.ui_text'))
          .layoutWeight(1)
        Button('完成')
          .id('hdy-custom-close')
          .fontSize(16)
          .height(44)
          .fontColor($r('app.color.ui_accent'))
          .backgroundColor(Color.Transparent)
          .onClick((): void => this.onClose())
      }
      .width('100%')
      TextInput({ text: this.label, placeholder: '应用名' })
        .id('hdy-custom-label')
        .enableAutoFill(false)
        .height(48)
        .fontSize(16)
        .backgroundColor($r('app.color.ui_surface'))
        .onChange((value: string): void => { this.label = value; this.clearStatus(); })
      TextInput({ text: this.bundle, placeholder: '包名' })
        .id('hdy-custom-bundle')
        .enableAutoFill(false)
        .height(48)
        .fontSize(15)
        .backgroundColor($r('app.color.ui_surface'))
        .onChange((value: string): void => { this.bundle = value; this.clearStatus(); })
      Row({ space: 12 }) {
        Button('匹配')
          .id('hdy-custom-match')
          .layoutWeight(1)
          .height(44)
          .backgroundColor($r('app.color.ui_container'))
          .fontColor($r('app.color.ui_accent'))
          .onClick((): void => { this.match(true); })
        Button(this.existing() ? '更新' : '保存')
          .id('hdy-custom-save')
          .layoutWeight(1)
          .height(44)
          .fontColor($r('app.color.ui_control'))
          .backgroundColor($r('app.color.ui_accent'))
          .onClick((): void => this.save())
      }
      .width('100%')
      .enabled(!!(this.label.trim() || this.bundle.trim()))
      if (this.message) {
        Text(this.message)
          .fontColor($r('app.color.ui_error'))
          .fontSize(14)
          .width('100%')
      }
      if (this.candidates.length > 0) {
        Text('请选择包名')
          .fontColor($r('app.color.ui_secondary'))
          .fontSize(14)
          .width('100%')
      }
      List() {
        if (this.candidates.length) {
          ForEach(this.candidates, (app: AppEntry, i: number) => {
            ListItem() { this.record(app, i, true) }
          }, (app: AppEntry): string => 'choice:' + app.bundleName)
        } else {
          ForEach(this.saved, (app: AppEntry, i: number) => {
            ListItem() { this.record(app, i, false) }
          }, (app: AppEntry, i: number): string => i + ':' + app.bundleName + ':' + app.label)
        }
      }
      .scrollBar(BarState.Off)
      .width('100%')
      .layoutWeight(1)
    }
    .padding({ left: 20, right: 20, top: 16, bottom: 20 })
    .width('100%')
    .height('100%')
    .enabled(!this.busy)
  }
}
