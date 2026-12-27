import { common } from '@kit.AbilityKit';
import { uiMaterial } from '@kit.ArkUI';
import core from 'libhiddify.so';
import { nodeMaterial } from '../components/Material';
import { copyProfileText } from '../profiles/ProfileOutput';
import { profileText } from '../profiles/ProfilePaste';
import { AppEntry } from './AppCatalog';
import { appList, appListIssue, clearAppList, exportAppLists, importAppLists, LIST_LIMIT, REGION_LABELS,
  resetSuggestions, restoreRemoved } from './AppRouting';
import { refreshSuggestions } from './AppRecommendations';
import { APP_REGIONS, AppLists, copyAppLists, currentApps } from './SettingsStore';
import { chooseListFile, saveListFile } from './ListFile';

@Component
export struct HdyAppListSheet {
  @Prop lists: AppLists;
  @Prop selfBundle: string;
  @Prop transfer: boolean;
  installed: () => AppEntry[] = (): AppEntry[] => [];
  publish: (data: AppLists) => void = (_data: AppLists): void => {};
  onClose: () => void = (): void => {};
  @State private pending: boolean = false;
  @State private notice: string = '';
  @State private issue: string = '';
  private alive: boolean = false;
  private epoch: number = 0;
  private readonly surface: uiMaterial.Material | undefined = nodeMaterial();

  aboutToAppear(): void {
    this.alive = true;
  }

  aboutToDisappear(): void {
    this.alive = false;
    this.epoch++;
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private alert(title: string, message: string, label: string, action: () => void): void {
    const token = this.epoch;
    this.getUIContext().showAlertDialog({
      title: title, message: message,
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: label, action: (): void => {
        if (this.alive && token === this.epoch) {
          action();
        }
      } }
    });
  }

  private update(next: AppLists, notice: string): void {
    this.issue = appListIssue(next, this.selfBundle);
    if (this.issue) {
      this.notice = '';
      return;
    }
    this.epoch++;
    this.pending = false;
    this.notice = notice;
    this.publish(next);
  }

  private region(index: number): void {
    const region = APP_REGIONS[index];
    if (!region || region === this.lists.region) {
      return;
    }
    const next = resetSuggestions(this.lists);
    next.region = region;
    this.update(next, this.lists.source ? '已停用原地区推荐，保留手选和排除项' : '');
  }

  private async refresh(source: string): Promise<void> {
    if (this.pending || !this.alive) {
      return;
    }
    this.pending = true;
    this.notice = '';
    this.issue = '';
    const token = ++this.epoch;
    const current = (): boolean => this.alive && this.epoch === token;
    try {
      const next = await refreshSuggestions(copyAppLists(this.lists), source, this.installed(), this.selfBundle, current);
      if (current() && next) {
        this.update(next, next.recommended.length ? '匹配 ' + next.recommended.length + ' 个，已选 ' +
          currentApps(next).length + ' 个' : '没有匹配的本机应用');
      }
    } catch (e) {
      if (current()) {
        this.issue = (e as Error).message || '获取名单失败';
      }
    } finally {
      if (current()) {
        this.pending = false;
      }
    }
  }

  private confirmImport(next: AppLists): void {
    this.alert('替换两份名单？', '仅代理 ' + next.include.selected.length + ' 个，绕过 ' +
      next.exclude.selected.length + ' 个。将替换手选和排除项，保留地区推荐。', '导入', (): void => {
      this.update(next, '已导入，返回后点「确定」保存');
    });
  }

  private async exchange(importing: boolean, file: boolean): Promise<void> {
    if (!this.alive || this.pending) {
      return;
    }
    const token = ++this.epoch;
    this.pending = true;
    this.notice = '';
    this.issue = '';
    let read = false;
    try {
      if (importing) {
        let input: string | undefined;
        if (file) {
          input = await chooseListFile(this.context(), LIST_LIMIT);
        } else {
          const task: Promise<string[]> = core.readPaste();
          input = profileText(await task);
        }
        if (input !== undefined && this.alive && token === this.epoch) {
          read = true;
          this.confirmImport(importAppLists(this.lists, input, this.selfBundle));
        }
      } else {
        const text = exportAppLists(this.lists, file);
        if (file) {
          if (!await saveListFile(this.context(), text, 'app-based routing.json')) {
            return;
          }
        } else {
          await copyProfileText(text);
        }
        if (this.alive && token === this.epoch) {
          this.notice = file ? '名单已导出' : '名单已复制';
        }
      }
    } catch (e) {
      if (this.alive && token === this.epoch) {
        this.issue = !read && importing && !file ? '读取剪贴板失败，请重新复制' :
          ((e as Error).message || '名单操作失败，请重试');
      }
    } finally {
      if (this.alive && token === this.epoch) {
        this.pending = false;
      }
    }
  }

  private clear(): void {
    const mode = this.lists.mode === 'exclude' ? '绕过' : '仅代理';
    this.alert('清空「' + mode + '」名单？', '同时停用此名单的地区推荐。另一份名单和应用清单不受影响。', '清空',
      (): void => { this.update(clearAppList(this.lists), '已清空「' + mode + '」名单'); });
  }

  @Builder
  regionSettings() {
    Row({ space: 10 }) {
      Text('地区').fontSize(16).fontColor($r('app.color.ui_text')).layoutWeight(1)
      Select(REGION_LABELS.map((name: string): SelectOption => {
        return { value: name };
      })).value(REGION_LABELS[APP_REGIONS.indexOf(this.lists.region)]).selected(APP_REGIONS.indexOf(this.lists.region))
        .id('hdy-apps-region').height(44).onSelect((index: number): void => this.region(index))
    }.width('100%')
    if (this.lists.region !== 'other') {
      Text('仅下载对应地区和模式的名单，在本机匹配。启用后每天检查更新。')
        .width('100%').fontSize(14).fontColor($r('app.color.ui_secondary'))
      Button(this.lists.source === 'hiddify' ? '更新 Hiddify 推荐' : '使用 Hiddify 推荐')
        .height(46).width('100%').fontSize(16).id('hdy-apps-online')
        .backgroundColor($r('app.color.ui_accent')).fontColor($r('app.color.ui_control'))
        .onClick((): void => { this.refresh('hiddify'); })
      if (this.lists.mode === 'exclude' && this.lists.region === 'cn') {
        Button(this.lists.source === 'local' ? '重新匹配鸿蒙常用应用' : '使用鸿蒙常用应用（离线）')
          .height(46).width('100%').fontSize(15).id('hdy-apps-local')
          .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
          .onClick((): void => { this.refresh('local'); })
      }
    } else {
      Text('此地区不提供推荐名单').fontSize(14).fontColor($r('app.color.ui_secondary'))
    }
    if (this.lists.source) {
      Row() {
        Text((this.lists.source === 'local' ? '鸿蒙常用应用' : 'Hiddify') + ' · ' + this.lists.recommended.length)
          .fontSize(15).fontColor($r('app.color.ui_text')).layoutWeight(1)
        Button('停用推荐').height(44).fontSize(15).id('hdy-apps-disable')
          .backgroundColor(Color.Transparent).fontColor($r('app.color.ui_accent'))
          .onClick((): void => this.update(resetSuggestions(this.lists), '保留手选和排除项'))
      }.width('100%')
    }
    if (appList(this.lists).deselected.length > 0) {
      Button('恢复排除项 · ' + appList(this.lists).deselected.length).height(44).width('100%').fontSize(15)
        .id('hdy-apps-restore').backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
        .onClick((): void => this.update(restoreRemoved(this.lists), '已恢复排除项'))
    }
  }

  @Builder
  files() {
    Text('仅包含两种模式下手选和排除的包名。').width('100%').fontSize(14).fontColor($r('app.color.ui_secondary'))
    Text('导入').fontSize(16).fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_text'))
    Row({ space: 10 }) {
      PasteButton({ icon: PasteIconStyle.LINES, text: PasteDescription.PASTE, buttonType: ButtonType.Capsule })
        .iconSize(18).fontSize(15).textIconSpace(6).id('hdy-apps-paste')
        .fontColor($r('app.color.ui_accent')).iconColor($r('app.color.ui_accent'))
        .backgroundColor($r('app.color.ui_container'))
        .height(48).padding({ left: 18, right: 18 })
        .onClick((_event: ClickEvent, result: PasteButtonOnClickResult): void => {
          if (result === PasteButtonOnClickResult.SUCCESS) {
            this.exchange(true, false);
          } else {
            this.issue = '未获得粘贴授权';
          }
        })
      Button('从文件导入').layoutWeight(1).height(48).id('hdy-apps-import').fontSize(15)
        .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
        .onClick((): void => { this.exchange(true, true); })
    }.width('100%')
    Text('导出').fontSize(16).fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_text'))
    Row({ space: 10 }) {
      Button('复制').height(48).id('hdy-apps-copy').fontSize(15).padding({ left: 30, right: 30 })
        .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
        .onClick((): void => { this.exchange(false, false); })
      Button('导出到文件').layoutWeight(1).height(48).id('hdy-apps-export').fontSize(15)
        .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
        .onClick((): void => { this.exchange(false, true); })
    }.width('100%')
    Button('清空当前名单').height(46).width('100%').fontSize(15).id('hdy-apps-clear')
      .backgroundColor(Color.Transparent).fontColor($r('app.color.ui_error'))
      .onClick((): void => this.clear())
  }

  build() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Text(this.transfer ? '分应用名单' : '地区推荐').layoutWeight(1)
          .fontSize(20).fontWeight(FontWeight.Medium).fontColor($r('app.color.ui_text'))
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.pending) {
          LoadingProgress().width(24).height(24).color($r('app.color.ui_accent'))
        }
        Button('完成').height(44).fontSize(15).id('hdy-apps-done')
          .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
          .onClick((): void => { this.onClose(); })
      }.width('100%').constraintSize({ minHeight: 48 }).id('hdy-apps-sheet-header')
      Scroll() {
        Column({ space: 14 }) {
          Column({ space: 14 }) {
            if (this.transfer) {
              this.files()
            } else {
              this.regionSettings()
            }
          }.width('100%').alignItems(HorizontalAlign.Start).enabled(!this.pending)
          .padding(16).borderRadius(20).backgroundColor($r('app.color.ui_surface'))
          .systemMaterial(this.surface)
          if (this.issue || this.notice) {
            Text(this.issue || this.notice).fontSize(14)
              .fontColor(this.issue ? $r('app.color.ui_error') : $r('app.color.ui_secondary'))
              .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 6 })))
          }
        }.width('100%').padding({ bottom: 16 })
      }.width('100%').layoutWeight(1).scrollBar(BarState.Off).align(Alignment.Top)
    }.height('100%').width('100%').padding({ top: 12, left: 20, right: 20, bottom: 16 })
  }
}
