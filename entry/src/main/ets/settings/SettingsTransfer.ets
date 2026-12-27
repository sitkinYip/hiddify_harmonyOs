import { common } from '@kit.AbilityKit';
import { uiMaterial } from '@kit.ArkUI';
import core from 'libhiddify.so';
import { nodeMaterial } from '../components/Material';
import { copyProfileText } from '../profiles/ProfileOutput';
import { chooseListFile, saveListFile } from './ListFile';
import { AppSettings } from './SettingsStore';
import { experimentalStack } from './TunnelOptions';
import { SettingsPreview, previewPreferences, exportPreferences } from './SettingsExchange';

@Component
export struct HdySettingsTransfer {
  @Prop config: AppSettings;
  @Prop importing: boolean;
  @Prop connected: boolean;
  @Prop selfBundle: string;
  onSave: (data: AppSettings) => Promise<boolean> = async (_data: AppSettings): Promise<boolean> => false;
  onDone: () => void = (): void => {};
  @State private busy: boolean = false;
  @State private errorText: string = '';
  private gone: boolean = false;
  private readonly surface: uiMaterial.Material | undefined = nodeMaterial();

  aboutToDisappear(): void {
    this.gone = true;
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private confirm(title: string, message: string, label: string): Promise<boolean> {
    return new Promise<boolean>((resolve) => {
      this.getUIContext().showAlertDialog({
        title: title, message: message,
        primaryButton: { value: '取消', action: (): void => resolve(false) },
        secondaryButton: { value: label, action: (): void => resolve(true) },
        cancel: (): void => resolve(false)
      });
    });
  }

  private async read(file: boolean): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.errorText = '';
    try {
      let text: string | undefined;
      if (file) {
        text = await chooseListFile(this.context(), 1024 * 1024);
      } else {
        const pasted: Promise<string[]> = core.readPaste();
        text = (await pasted)[0] ?? '';
      }
      if (text === undefined || this.gone) {
        return;
      }
      const baseline = JSON.stringify(this.config);
      let plan: SettingsPreview;
      try {
        plan = previewPreferences(this.config, text, this.selfBundle);
      } catch (issue) {
        this.errorText = (issue as Error).message || '无法读取设置';
        return;
      }
      const change = this.connected ? '连接可能短暂中断。' : '';
      if (!await this.confirm('导入 ' + plan.count + ' 项设置？',
        '将覆盖对应设置，保留订阅和节点。' + change + plan.warning, '导入') || this.gone) {
        return;
      }
      const stack = experimentalStack(this.config, plan.value);
      if (stack && (!await this.confirm('启用实验网络栈？',
        stack + ' 仍处于实验阶段，切换时可能短暂断网。若无法联网，请在入站设置中切回 gVisor。取消将放弃本次导入。',
        '确认启用并导入') || this.gone)) {
        return;
      }
      if (baseline !== JSON.stringify(this.config)) {
        this.errorText = '当前设置已变化，请重新选择文件或粘贴';
        return;
      }
      if (await this.onSave(plan.value) && !this.gone) {
        this.getUIContext().getPromptAction().showToast({ message: '设置已导入' });
        this.onDone();
      }
    } catch {
      this.errorText = file ? '请选择不超过 1 MB 的设置 JSON 文件' : '未能导入，请重新复制设置';
    } finally {
      this.busy = false;
    }
  }

  private async write(file: boolean, anonymous: boolean): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.errorText = '';
    try {
      if (!anonymous && !await this.confirm('导出完整设置？',
        '可能包含 WARP 许可、配对码、共享密码和自定义地址。' +
        (file ? '请将文件保存在安全位置。' : '有剪贴板权限的应用可能读取这些内容。'), file ? '保存' : '复制')) {
        return;
      }
      if (this.gone) {
        return;
      }
      const text = exportPreferences(this.config, anonymous);
      if (file) {
        if (!await saveListFile(this.context(), text, anonymous ? 'Hiddify-settings.json' : 'Hiddify-private.json')) {
          return;
        }
      } else {
        await copyProfileText(text);
      }
      if (!this.gone) {
        this.getUIContext().getPromptAction().showToast({ message: file ? '设置已保存' : '已复制设置' });
      }
    } catch {
      this.errorText = file ? '保存失败，请检查存储空间' : '复制失败，请重试';
    } finally {
      this.busy = false;
    }
  }

  @Builder
  exportGroup(anonymous: boolean) {
    Column({ space: 14 }) {
      Row() {
        Text(anonymous ? '匿名设置' : '完整设置').fontSize(17).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.ui_text'))
        Blank()
        SymbolGlyph(anonymous ? $r('sys.symbol.lock_shield') : $r('sys.symbol.doc_text'))
          .fontSize('21vp').fontColor([$r('app.color.ui_secondary')])
      }.width('100%')
      if (!anonymous) {
        Text('可能包含许可密钥和共享密码').fontSize(14).fontColor($r('app.color.ui_secondary'))
      }
      Row({ space: 10 }) {
        Button('复制').fontSize(15).height(48).layoutWeight(1).id(anonymous ? 'hdy-pref-copy' : 'hdy-pref-copy-full')
          .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
          .onClick((): void => { this.write(false, anonymous); })
        Button('保存文件').fontSize(15).height(48).layoutWeight(1).id(anonymous ? 'hdy-pref-save' : 'hdy-pref-save-full')
          .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
          .onClick((): void => { this.write(true, anonymous); })
      }.width('100%')
    }.alignItems(HorizontalAlign.Start).width('100%').padding(18).borderRadius(22)
    .backgroundColor(this.surface ? Color.Transparent : $r('app.color.ui_surface')).systemMaterial(this.surface)
  }

  build() {
    Column({ space: 16 }) {
      if (this.importing) {
        Row({ space: 12 }) {
          PasteButton({ icon: PasteIconStyle.LINES, text: PasteDescription.PASTE, buttonType: ButtonType.Capsule })
            .iconSize(18).fontSize(15).textIconSpace(6).id('hdy-pref-paste')
            .fontColor($r('app.color.ui_accent')).iconColor($r('app.color.ui_accent'))
            .backgroundColor($r('app.color.ui_container')).height(48).padding({ left: 22, right: 22 })
            .onClick((_event: ClickEvent, result: PasteButtonOnClickResult): void => {
              if (result === PasteButtonOnClickResult.SUCCESS) {
                this.read(false);
              } else {
                this.errorText = '未获得粘贴授权';
              }
            })
          Button('选择 JSON 文件').fontSize(15).height(48).layoutWeight(1).id('hdy-pref-file')
            .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
            .onClick((): void => { this.read(true); })
        }.width('100%')
      } else {
        this.exportGroup(true)
        this.exportGroup(false)
      }
      if (this.busy) {
        LoadingProgress().color($r('app.color.ui_accent')).width(30).height(30)
      }
      if (this.errorText) {
        Text(this.errorText).fontSize(14).fontColor($r('app.color.ui_error')).id('hdy-pref-error')
      }
    }.width('100%').padding({ top: 12, bottom: 12 }).enabled(!this.busy)
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 8 })))
  }
}
