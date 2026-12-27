import { common } from '@kit.AbilityKit';
import core from 'libhiddify.so';
import { profileText } from '../profiles/ProfilePaste';
import { scanProfile } from '../profiles/ProfileInputs';
import { appendNodes, editorJson, editableSource, needsConversion } from '../profiles/EditorImport';
import { protectedContent } from '../profiles/Subscription';
import { authError, ProfileAuth, ProfileStore, VpnProfile } from '../profiles/ProfileStore';
import { subscriptionOrigin } from '../profiles/ProfileOverrides';
import { MAX_INTERVAL_HOURS } from '../profiles/ProfileSchedule';
import { nodeReport } from '../profiles/ProfileReport';
import { emptyFilter, hasFilter, normalizedFilter, ProfileFilter } from '../profiles/ProfileFilter';
import { detailDate, detailInterval, EditableNode, formatProfileJson, ProfileDocument } from '../profiles/ProfileDocument';
import { ProtocolDraft } from '../profiles/ProtocolDraft';
import { HdyProtocolForm } from './HdyProtocolForm';
import { HdySetting } from '../settings/SettingsWidgets';
import { displaySize } from './HdyProfileCard';
import { HdyProfileShare } from './HdyProfileShare';
import { HdyProfileFilter } from './HdyProfileFilter';
import { noQuotaLimit } from '../profiles/ProfileQuota';
import { keepLabel, keepSettings, KeepTop } from '../profiles/KeepTop';
import { HdyKeepTop } from './HdyKeepTop';

export class ProfileDetailsController {
  back: () => void = (): void => {};
}

interface EditSnapshot {
  content: string;
  converted: boolean;
}

enum DetailPage {
  Profile,
  Share,
  Filter,
  Keep,
  Raw,
  Nodes,
  Node,
  Clean,
  NodeShare
}

@Component
export struct HdyProfileDetails {
  @Prop profile: VpnProfile;
  @Prop busy: boolean;
  @Prop shareFirst: boolean = false;
  @Prop shareTag: string = '';
  @Prop editLocalFirst: boolean = false;
  @Prop creating: boolean = false;
  onLocal: (name: string, body: string) => void = (_name: string, _body: string): void => {};
  controller: ProfileDetailsController = new ProfileDetailsController();
  onBack: () => void = (): void => {};
  onKeep: (profile: VpnProfile, value: KeepTop) => Promise<boolean> = async (): Promise<boolean> => false;
  onSave: (name: string, content: string, intervalHours: number, auth?: ProfileAuth,
    filter?: ProfileFilter, enabledHints?: string[]) => Promise<boolean> =
    async (): Promise<boolean> => false;
  onRemove: () => void = (): void => {};
  onUnlock: (password: string) => void = (_password: string): void => {};

  @State private page: DetailPage = DetailPage.Profile;
  @State private loading: boolean = true;
  @State private failed: boolean = false;
  @State private restricted: boolean = false;
  @State private ciphertext: string = '';
  @State private encryptedFields: boolean = false;
  @State private canUnlock: boolean = false;
  @State private saving: boolean = false;
  @State private label: string = '';
  @State private source: string = '';
  @State private reveal: boolean = false;
  @State private content: string = '';
  @State private interval: string = '0';
  @State private enabledUpdate: boolean = false;
  @State private usingAuth: boolean = false;
  @State private editAuth: boolean = false;
  @State private username: string = '';
  @State private password: string = '';
  @State private unlockPassword: string = '';
  @State private rules: ProfileFilter = emptyFilter();
  @State private ruleDraft: ProfileFilter = emptyFilter();
  private originalRules: string = '';
  @State private hintKeys: string[] = [];
  @State private draft: string = '';
  @State private nodeRows: EditableNode[] = [];
  @State private query: string = '';
  @State private limit: number = 48;
  @State private structured: boolean = false;
  @State private selectingProtocol: boolean = false;
  @State private duplicateCount: number = 0;
  @State private canEditNodes: boolean = false;
  @State private shareBody: string = '';
  @State private shareName: string = '';
  @State private undoAvailable: boolean = false;
  @State private cleanCopies: boolean = false;
  @State private cleanUnsafe: boolean = false;
  @State private cleanUnreadable: boolean = false;
  @State private riskyCount: number = 0;
  @State private brokenCount: number = 0;
  @State private converted: boolean = false;
  private convertedBody: string = '';
  private history: EditSnapshot[] = [];
  private backAction: () => void = (): void => this.back();
  private documentVersion: number = 0;
  private active: boolean = false;
  private original: string = '';
  private document: ProfileDocument = new ProfileDocument('');
  private nodeForm: ProtocolDraft = new ProtocolDraft();
  private current?: EditableNode;

  aboutToAppear(): void {
    this.active = true;
    this.controller.back = this.backAction;
    this.label = this.profile.name;
    this.hintKeys = this.profile.hints?.enabled.slice() ?? [];
    const hours = this.profile.intervalHours ?? -1;
    this.enabledUpdate = hours >= 0;
    this.interval = Math.max(0, hours).toString();
    this.usingAuth = this.profile.hasAuth ?? false;
    if (this.creating) {
      this.original = '{"outbounds":[]}';
      this.originalRules = JSON.stringify(this.rules);
      this.setContent(this.original, false);
      this.page = DetailPage.Nodes;
      this.loading = false;
      return;
    }
    this.load();
  }

  aboutToDisappear(): void {
    this.active = false;
    if (this.controller.back === this.backAction) {
      this.controller.back = (): void => {};
    }
    this.history = [];
    this.shareBody = '';
    this.convertedBody = '';
    this.password = '';
    this.unlockPassword = '';
  }

  private async load(): Promise<void> {
    this.failed = false;
    this.loading = true;
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const store = new ProfileStore(ctx);
      const detail = await store.detail(this.profile.id);
      if (this.profile.protectedConfig || !detail.content) {
        try {
          const sealed = await store.sealedDetail(this.profile.id, this.profile.updatedAt);
          if (!this.active) {
            return;
          }
          this.ciphertext = sealed.text ?? '';
          this.canUnlock = !!sealed.unlockable;
          this.encryptedFields = sealed.kind === 'fields';
          if (this.encryptedFields) {
            detail.content = this.ciphertext;
          }
        } catch {
          // An older installation may have a password-authorized profile
          // without its original app key. Never expose its body here.
          this.canUnlock = true;
        }
      }
      if (this.active) {
        this.restricted = !!this.profile.protectedConfig || !detail.content;
        this.rules = this.restricted ? emptyFilter() : normalizedFilter(this.profile.filter) ?? emptyFilter();
        this.originalRules = JSON.stringify(this.rules);
        this.source = detail.source;
        this.original = detail.content;
        this.setContent(detail.content);
        if (this.shareFirst && this.shareTag && !this.restricted) {
          const body = await editorJson(detail.content, this.shareTag);
          if (this.active) {
            this.shareBody = body;
            this.shareName = this.shareTag;
            this.page = DetailPage.NodeShare;
          }
        } else if (this.shareFirst && (!this.restricted || this.ciphertext)) {
          this.page = DetailPage.Share;
        } else if (!this.restricted && detail.content.length <= 1024 * 1024 &&
          needsConversion(detail.content, this.document)) {
          try {
            const normalized = await editableSource(detail.content);
            if (this.active) {
              this.convertedBody = normalized;
              this.converted = true;
              this.setContent(detail.content, false);
            }
          } catch {
            // Unrecognized formats remain available for raw editing.
          }
        }
        if (this.active && this.editLocalFirst && this.canEditNodes && !this.restricted) {
          this.page = DetailPage.Nodes;
        }
      }
    } catch {
      this.failed = true;
    } finally {
      this.loading = false;
    }
  }

  private setContent(text: string, remember: boolean = true): void {
    if (remember && this.content && this.content !== text) {
      const snapshot: EditSnapshot = { content: this.content, converted: this.converted };
      this.history = [snapshot].concat(this.history ?? []).slice(0, 8);
      this.undoAvailable = true;
    }
    this.content = text;
    this.documentVersion++;
    this.document = new ProfileDocument(this.convertedBody && text === this.original ? this.convertedBody : text);
    this.canEditNodes = this.document.rows.length > 0;
    this.duplicateCount = this.document.duplicates.size;
    this.riskyCount = this.document.unsafe.length;
    this.brokenCount = this.document.unreadable.length;
    this.filter('');
  }

  private undo(): void {
    const before = this.history.shift();
    if (before !== undefined) {
      this.converted = before.converted;
      this.setContent(before.content, false);
      this.undoAvailable = this.history.length > 0;
    }
  }

  private async append(scan: boolean): Promise<void> {
    if (this.restricted || this.busy || this.saving) {
      return;
    }
    this.saving = true;
    try {
      let text = '';
      if (scan) {
        const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
        const rows = await scanProfile(ctx, false);
        if (!rows.length) {
          return;
        }
        text = rows[0].text;
      } else {
        const task: Promise<string[]> = core.readPaste();
        text = profileText(await task);
      }
      if (!text || protectedContent(text)) {
        this.hint(text ? '无法追加受保护的配置' : '没有可添加的节点');
        return;
      }
      const result = await appendNodes(this.document, this.content, text);
      if (!this.active || this.page !== DetailPage.Nodes) {
        return;
      }
      const preview = new ProfileDocument(result);
      if (!preview.rows.length || preview.rows.length <= this.document.rows.length) {
        this.hint('没有可添加的节点或配置过大');
        return;
      }
      const count = preview.rows.length - this.document.rows.length;
      const convert = preview.format !== this.document.format;
      const apply = (): void => {
        if (this.active && this.page === DetailPage.Nodes && !this.restricted) {
          this.setContent(result);
          this.converted = this.converted || convert;
          this.hint('已添加 ' + count + ' 个节点');
        }
      };
      if (convert) {
        this.getUIContext().showAlertDialog({
          title: '转换为 sing-box JSON？',
          message: '两份配置格式不同。将转换可识别的节点，原格式中的注释和其他设置可能丢失。',
          primaryButton: { value: '取消', action: (): void => {} },
          secondaryButton: { value: '转换并添加', action: apply }
        });
      } else {
        apply();
      }
    } catch {
      this.hint(scan ? '未识别到可用的节点配置' : '剪贴板中没有可添加的节点');
    } finally {
      this.saving = false;
    }
  }

  private nodeMenu(action: string, row: EditableNode): void {
    if (this.restricted || this.busy || this.saving) {
      return;
    }
    try {
      if (action === 'copy') {
        this.setContent(this.document.duplicate(row));
        this.hint('已复制节点');
        return;
      }
      const body = this.document.single(row);
      if (action === 'local') {
        if (this.changed()) {
          this.hint('请先保存配置更改');
          return;
        }
        this.onLocal(row.name || row.protocol, body);
        return;
      }
      this.shareName = row.name || row.protocol;
      this.shareBody = body;
      this.move(DetailPage.NodeShare);
    } catch {
      this.hint('无法读取节点或所需的前置节点');
    }
  }

  private cleanup(): void {
    const ids = this.document.removals(this.cleanCopies, this.cleanUnsafe, this.cleanUnreadable);
    if (!ids.length) {
      this.hint('所选节点仍被其他节点或分组使用');
      return;
    }
    try {
      this.setContent(this.document.remove(ids, true));
      this.move(DetailPage.Nodes);
      this.hint('已清理 ' + ids.length + ' 个节点');
    } catch {
      this.hint('请至少保留一个节点');
    }
  }

  private filter(value: string): void {
    this.query = value;
    this.nodeRows = this.document.filter(value);
    this.limit = 48;
  }

  private hint(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message });
    } catch {
      // The window can be destroyed while the save request completes.
    }
  }

  private auth(): ProfileAuth | undefined {
    if (this.usingAuth && this.editAuth) {
      return { username: this.username.trim(), password: this.password };
    }
    if (!this.usingAuth && this.profile.hasAuth) {
      return { username: '', password: '' };
    }
    return undefined;
  }

  private hours(): number {
    return this.enabledUpdate ? Number(this.interval) : -1;
  }

  private changed(): boolean {
    return this.label.trim() !== this.profile.name || this.content !== this.original ||
      this.hours() !== (this.profile.intervalHours ?? -1) || this.auth() !== undefined ||
      JSON.stringify(this.hintKeys) !== JSON.stringify(this.profile.hints?.enabled ?? []) ||
      JSON.stringify(this.rules) !== this.originalRules;
  }

  private async save(): Promise<void> {
    if (this.busy || this.saving || !this.changed()) {
      return;
    }
    if (!this.label.trim() && !this.creating) {
      this.hint('请输入配置名称');
      return;
    }
    if (this.enabledUpdate && (!/^\d{1,4}$/.test(this.interval) || this.hours() > MAX_INTERVAL_HOURS)) {
      this.hint('更新周期填 0–8760 的整数，0 表示自动');
      return;
    }
    const auth = this.auth();
    if (auth) {
      const error = authError(auth, this.source);
      if (this.usingAuth && !auth.username) {
        this.hint('请输入用户名');
        return;
      }
      if (error) {
        this.hint(error);
        return;
      }
    }
    this.saving = true;
    try {
      const label = this.label.trim() || this.document.rows[0]?.name || '本地配置';
      await this.onSave(label, this.content, this.hours(), auth, this.restricted ? undefined : this.rules,
        this.profile.hints ? this.hintKeys : undefined);
    } catch {
      if (this.active) {
        this.hint('配置未保存，请重试');
      }
    } finally {
      this.saving = false;
    }
  }

  private discard(done: () => void): void {
    this.getUIContext().showAlertDialog({
      message: '放弃未保存的更改？',
      primaryButton: { value: '继续编辑', action: (): void => {} },
      secondaryButton: { value: '放弃', fontColor: $r('app.color.ui_error'), action: done }
    });
  }

  private move(next: DetailPage): void {
    this.reveal = false;
    this.getUIContext().getFocusController().clearFocus();
    this.getUIContext().animateTo({ duration: 190, curve: Curve.EaseOut }, (): void => { this.page = next; });
  }

  private nodeChanged(): boolean {
    return this.draft !== (this.current?.text ?? '') || (this.structured && this.nodeForm.changed);
  }

  private back(): void {
    if (this.busy || this.saving) {
      return;
    }
    if (this.page === DetailPage.NodeShare || this.page === DetailPage.Clean) {
      this.shareBody = '';
      if (this.shareFirst) {
        this.onBack();
      } else {
        this.move(DetailPage.Nodes);
      }
    } else if (this.page === DetailPage.Node) {
      if (this.nodeChanged()) {
        this.discard((): void => this.move(DetailPage.Nodes));
      } else {
        this.move(DetailPage.Nodes);
      }
    } else if ((this.page === DetailPage.Raw && this.draft !== this.content) ||
      (this.page === DetailPage.Filter && JSON.stringify(this.ruleDraft) !== JSON.stringify(this.rules))) {
      this.discard((): void => this.move(DetailPage.Profile));
    } else if (this.page !== DetailPage.Profile && !this.shareFirst && !this.creating) {
      this.move(DetailPage.Profile);
    } else if (!this.loading && !this.failed && this.changed()) {
      this.discard((): void => this.onBack());
    } else {
      this.onBack();
    }
  }

  private editNode(row?: EditableNode): void {
    this.current = row;
    this.draft = row?.text ?? '';
    this.nodeForm = new ProtocolDraft(this.document.format, row?.protocol ?? 'vless', this.draft);
    this.structured = this.nodeForm.available;
    this.selectingProtocol = !row && this.structured;
    this.move(DetailPage.Node);
  }

  private nodeSource(): void {
    try {
      this.draft = !this.current && !this.nodeForm.changed ? '' : this.nodeForm.render(false);
      this.structured = false;
    } catch (reason) {
      this.hint((reason as Error).message);
    }
  }

  private applyDraft(): void {
    if (this.busy || this.saving) {
      return;
    }
    try {
      if (this.page === DetailPage.Filter) {
        this.rules = normalizedFilter(this.ruleDraft) ?? emptyFilter();
        this.move(DetailPage.Profile);
      } else if (this.page === DetailPage.Node) {
        if (this.current && !this.nodeChanged()) {
          this.move(DetailPage.Nodes);
          return;
        }
        const value = this.structured ? this.nodeForm.render() : this.draft;
        this.setContent(this.document.replace(this.current?.index ?? -1, value));
        this.move(DetailPage.Nodes);
      } else {
        if (!this.draft.trim()) {
          this.hint('配置内容不能为空');
          return;
        }
        this.setContent(this.draft);
        this.move(DetailPage.Profile);
      }
    } catch (reason) {
      this.hint((reason as Error).message || '无法应用更改');
    }
  }

  private removeNodes(row?: EditableNode): void {
    const indices = row ? [row.index] : this.document.duplicateIndices;
    this.getUIContext().showAlertDialog({
      title: row ? '删除这个节点？' : '清理 ' + indices.length + ' 个重复节点？',
      message: row ? '保存配置后生效。' : '只移除内容完全相同的重复项，保存配置后生效。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: row ? '删除' : '清理', fontColor: $r('app.color.ui_error'), action: (): void => {
        try {
          this.setContent(this.creating && indices.length === this.document.rows.length ?
            this.original : this.document.remove(indices));
          this.move(DetailPage.Nodes);
        } catch {
          this.hint('请至少保留一个节点');
        }
      } }
    });
  }

  private title(): string {
    switch (this.page) {
      case DetailPage.Share: return '分享配置';
      case DetailPage.NodeShare: return '分享节点';
      case DetailPage.Clean: return '清理节点';
      case DetailPage.Filter: return '节点筛选';
      case DetailPage.Keep: return '保留节点';
      case DetailPage.Raw: return '编辑原文';
      case DetailPage.Nodes: return this.creating ? '新建配置' : '编辑节点';
      case DetailPage.Node: return this.current ? '编辑节点' : '添加节点';
      default: return '配置详情';
    }
  }

  @Builder
  header() {
    Row({ space: 6 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.arrow_left')).fontSize('22vp').fontColor([$r('app.color.ui_text')])
      }
      .width(44)
      .height(44)
      .backgroundColor(Color.Transparent)
      .id('hdy-detail-back')
      .accessibilityText('返回')
      .enabled(!this.busy && !this.saving)
      .onClick((): void => this.back())
      Text(this.title())
        .fontSize(23)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.ui_text'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      if (this.busy || this.saving) {
        LoadingProgress().width(28).height(28).color($r('app.color.ui_accent'))
      } else if (!this.loading && !this.failed && this.page === DetailPage.Profile) {
        Button('保存')
          .id('hdy-detail-save')
          .height(44)
          .fontSize(16)
          .fontColor($r('app.color.ui_control'))
          .backgroundColor($r('app.color.ui_accent'))
          .enabled(this.changed())
          .onClick((): void => { this.save(); })
    } else if (this.page === DetailPage.Raw || (this.page === DetailPage.Node && !this.selectingProtocol) ||
      this.page === DetailPage.Filter) {
        Button('应用')
          .id('hdy-detail-apply')
          .height(44)
          .fontSize(16)
          .fontColor($r('app.color.ui_control'))
          .backgroundColor($r('app.color.ui_accent'))
          .onClick((): void => this.applyDraft())
      } else if (this.page === DetailPage.Nodes) {
        if (this.undoAvailable) {
          Button('撤销').id('hdy-detail-undo').height(44).fontSize(15)
            .fontColor($r('app.color.ui_accent')).backgroundColor(Color.Transparent)
            .onClick((): void => this.undo())
        }
        if (this.creating) {
          Button('保存').height(44).fontSize(16).id('hdy-create-profile')
            .backgroundColor($r('app.color.ui_accent')).fontColor($r('app.color.ui_control'))
            .enabled(this.canEditNodes).onClick((): void => { this.save(); })
        }
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.plus')).fontSize('22vp').fontColor([$r('app.color.ui_accent')])
        }
        .id('hdy-detail-add-node')
        .accessibilityText('添加节点')
        .width(44).height(44)
        .backgroundColor(Color.Transparent)
        .onClick((): void => this.editNode())
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 48 })
  }

  @Builder
  metric(label: string, value: string) {
    Row({ space: 14 }) {
      Text(label).fontSize(15).fontColor($r('app.color.ui_secondary'))
      Text(value)
        .fontSize(15)
        .fontColor($r('app.color.ui_text'))
        .textAlign(TextAlign.End)
        .layoutWeight(1)
    }
    .width('100%')
    .constraintSize({ minHeight: 34 })
  }

  @Builder
  updateOptions() {
    HdySetting({
      icon: $r('sys.symbol.clock_fill'), label: '自动更新', switchRow: true, checked: this.enabledUpdate,
      onSwitch: (value: boolean): void => { this.enabledUpdate = value; }
    }).id('hdy-detail-auto')
    if (this.enabledUpdate) {
      Column({ space: 4 }) {
        Row({ space: 8 }) {
          Text(detailInterval(this.hours(), this.profile.serverHours ?? 0))
            .fontSize(14)
            .layoutWeight(1)
            .fontColor($r('app.color.ui_accent'))
          TextInput({ text: this.interval, placeholder: '0' })
            .id('hdy-detail-hours')
            .type(InputType.Number)
            .maxLength(4)
            .enableAutoFill(false)
            .width(82)
            .height(42)
            .fontSize(15)
            .backgroundColor($r('app.color.ui_surface'))
            .onChange((s: string): void => { this.interval = s; })
          Text('小时').fontSize(14).fontColor($r('app.color.ui_secondary'))
        }
        .width('100%')
        Slider({ value: this.hours(), min: 0, max: Math.max(96, this.profile.intervalHours ?? 0, this.hours()), step: 1 })
          .selectedColor($r('app.color.ui_accent'))
          .blockColor($r('app.color.ui_accent'))
          .showTips(true)
          .width('100%')
          .id('hdy-detail-slider')
          .onChange((value: number): void => { this.interval = Math.round(value).toString(); })
      }
      .width('100%')
      .transition(TransitionEffect.OPACITY)
    }
  }

  @Builder
  credentials() {
    HdySetting({
      icon: $r('sys.symbol.lock'), label: '订阅认证', switchRow: true, checked: this.usingAuth,
      onSwitch: (value: boolean): void => {
        this.usingAuth = value;
        this.editAuth = value && !this.profile.hasAuth;
        this.username = '';
        this.password = '';
      }
    }).id('hdy-detail-auth')
    if (this.usingAuth && this.editAuth) {
      Column({ space: 10 }) {
        TextInput({ text: this.username, placeholder: '用户名' })
          .id('hdy-detail-username')
          .height(48).maxLength(256).enableAutoFill(false)
          .backgroundColor($r('app.color.ui_surface'))
          .onChange((s: string): void => { this.username = s; })
        TextInput({ text: this.password, placeholder: '密码' })
          .id('hdy-detail-password')
          .type(InputType.Password)
          .height(48).maxLength(1024).enableAutoFill(false)
          .backgroundColor($r('app.color.ui_surface'))
          .onChange((s: string): void => { this.password = s; })
        Text('下次更新时验证用户名和密码。')
          .fontSize(13)
          .fontColor($r('app.color.ui_secondary'))
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    } else if (this.usingAuth) {
      Button('更换用户名和密码')
        .height(44)
        .padding({ left: 16, right: 16 })
        .fontSize(15)
        .fontColor($r('app.color.ui_accent'))
        .backgroundColor($r('app.color.ui_container'))
        .onClick((): void => { this.editAuth = true; })
    } else if (this.profile.hasAuth) {
      Text('保存后将移除已存的凭据。').fontSize(14).fontColor($r('app.color.ui_error'))
    }
  }

  @Builder
  overrideRow(key: string, label: string, summary: string, icon: Resource) {
    HdySetting({ label: label, summary: summary, icon: icon, switchRow: true, checked: this.hintKeys.includes(key),
      onSwitch: (checked: boolean): void => {
        if (!checked) {
          this.hintKeys = this.hintKeys.filter(k => k !== key);
          return;
        }
        if (key === 'chain' || key === 'ip' || key === 'test') {
          const message = key === 'chain' ?
            '未指定全局链式代理时，流量会再经过 ' + summary + '。启用即表示同意该服务的使用条款。' :
            '将通过节点访问 ' + summary + '，对方可见节点出口 IP。' +
            (summary.startsWith('http:') ? '此地址使用未加密的 HTTP。' : '');
          this.getUIContext().showAlertDialog({
            title: label + '？', message: message,
            primaryButton: { value: '取消', action: (): void => {} },
            secondaryButton: { value: '允许', action: (): void => {
              if (this.active && !this.hintKeys.includes(key)) {
                this.hintKeys = this.hintKeys.concat(key);
              }
            } }
          });
        } else {
          this.hintKeys = this.hintKeys.concat(key);
        }
      }
    }).id('hdy-profile-hint-' + key)
  }

  @Builder
  overrides() {
    if (this.profile.hints) {
      Divider().color($r('app.color.ui_divider'))
      Text('订阅提供的设置').fontSize(15).fontColor($r('app.color.ui_accent')).width('100%')
      if (this.profile.hints.test) {
        this.overrideRow('test', '使用订阅测速地址', subscriptionOrigin(this.profile.hints.test), $r('sys.symbol.bolt'))
      }
      if (this.profile.hints.ip) {
        this.overrideRow('ip', '使用订阅 IP 查询服务', subscriptionOrigin(this.profile.hints.ip), $r('sys.symbol.network_acceleration'))
      }
      if (this.profile.hints.size) {
        this.overrideRow('fragment', '使用订阅 TLS 分片', this.profile.hints.size + ' 字节 · ' +
          this.profile.hints.sleep + ' 毫秒，手动设置优先', $r('sys.symbol.lock'))
      }
      if (this.profile.hints.quicOff) {
        this.overrideRow('quic', '允许此订阅使用 QUIC', '', $r('sys.symbol.network_acceleration'))
      }
      if (this.profile.hints.chain) {
        this.overrideRow('chain', '使用订阅落地代理', this.profile.hints.chain === 'psiphon' ? 'Psiphon' :
          'Cloudflare WARP · ' + this.profile.hints.chain, $r('sys.symbol.link'))
      }
    }
  }

  @Builder
  metadata() {
    Text('名称').fontSize(14).fontColor($r('app.color.ui_secondary'))
    TextInput({ text: this.label, placeholder: '配置名称' })
      .id('hdy-detail-name')
      .height(52)
      .maxLength(100)
      .enableAutoFill(false)
      .borderRadius(14)
      .backgroundColor($r('app.color.ui_surface'))
      .onChange((value: string): void => { this.label = value; })
    if (this.source) {
      Row({ space: 8 }) {
        Text('订阅链接').fontSize(14).fontColor($r('app.color.ui_secondary')).layoutWeight(1)
        Button(this.reveal ? '隐藏' : '显示')
          .id('hdy-detail-reveal')
          .height(44)
          .fontSize(15)
          .fontColor($r('app.color.ui_accent'))
          .backgroundColor(Color.Transparent)
          .onClick((): void => { this.reveal = !this.reveal; })
      }
      .width('100%')
      if (this.reveal) {
        Text(this.source)
          .fontSize(14)
          .fontColor($r('app.color.ui_text'))
          .wordBreak(WordBreak.BREAK_ALL)
          .privacySensitive(true)
      }
    }
    if (this.profile.remote) {
      this.updateOptions()
      if (!this.restricted && (/^https:\/\//i.test(this.source) || this.profile.hasAuth)) {
        this.credentials()
      }
    }
    Divider().color($r('app.color.ui_divider'))
    this.metric('上次更新', detailDate(this.profile.updatedAt))
    this.overrides()
    if (this.profile.omissions) {
      Text(nodeReport(this.profile.nodes.length, this.profile.omissions))
        .id('hdy-detail-node-report')
        .fontSize(14).fontColor($r('app.color.ui_secondary'))
        .width('100%').lineHeight(21)
    }
    if (this.profile.lastFailure) {
      Text(this.profile.lastFailure)
        .fontSize(14)
        .fontColor($r('app.color.ui_error'))
    }
    if (this.profile.remote && (this.profile.upload || this.profile.download || this.profile.total || this.profile.unlimited)) {
      this.metric('上传 / 下载', displaySize(this.profile.upload) + ' / ' + displaySize(this.profile.download))
      if (noQuotaLimit(this.profile)) {
        this.metric('总流量', '不限量')
      } else if (this.profile.total > 0) {
        this.metric('总流量', displaySize(this.profile.total))
        Progress({
          value: Math.min(this.profile.total, this.profile.upload + this.profile.download), total: this.profile.total,
          type: ProgressType.Linear
        }).width('100%').color($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_divider'))
      }
    }
    if (this.profile.expire > 0) {
      this.metric('到期时间', detailDate(this.profile.expire * 1000))
    }
    Divider().color($r('app.color.ui_divider'))
  }

  @Builder
  unlock() {
    Column({ space: 10 }) {
      TextInput({ text: this.unlockPassword, placeholder: '授权密码' })
        .id('hdy-detail-unlock-password')
        .type(InputType.Password)
        .height(48).enableAutoFill(false)
        .backgroundColor($r('app.color.ui_surface'))
        .onChange((password: string): void => { this.unlockPassword = password; })
      Button('解锁配置')
        .id('hdy-detail-unlock')
        .height(46).width('100%')
        .fontSize(16)
        .fontColor($r('app.color.ui_accent'))
        .backgroundColor($r('app.color.ui_container'))
        .enabled(this.unlockPassword.length > 0 && !this.saving && !this.busy)
        .onClick((): void => this.confirmUnlock())
    }.width('100%')
  }

  private confirmUnlock(): void {
    if (!this.profile.protectedConfig || !this.unlockPassword || this.saving || this.busy) {
      return;
    }
    if (this.changed()) {
      this.hint('请先保存配置更改');
      return;
    }
    this.getUIContext().getFocusController().clearFocus();
    this.getUIContext().showAlertDialog({
      title: '解锁配置？',
      message: '解锁后会保存可编辑的明文配置。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '解锁', action: (): void => {
        if (this.active && this.profile.protectedConfig && !this.saving && !this.busy && this.unlockPassword) {
          const password = this.unlockPassword;
          this.unlockPassword = '';
          this.onUnlock(password);
        }
      } }
    });
  }

  @Builder
  overview() {
    Scroll() {
      Column({ space: 8 }) {
        this.metadata()
        if (this.restricted) {
          if (this.ciphertext) {
            HdySetting({ icon: $r('sys.symbol.lock'), label: '分享原始密文',
              onOpen: (): void => this.move(DetailPage.Share) }).id('hdy-detail-share-sealed')
          }
          if (this.encryptedFields) {
            HdySetting({ icon: $r('sys.symbol.doc_text'), label: '编辑未加密字段',
              onOpen: (): void => {
                this.draft = this.content;
                this.move(DetailPage.Raw);
              } }).id('hdy-detail-raw-fields')
          }
          if (this.profile.protectedConfig && this.canUnlock) {
            this.unlock()
          }
        } else {
          HdySetting({
            icon: $r('sys.symbol.slider_horizontal_2'), label: '节点筛选',
            summary: hasFilter(this.rules) ? '已启用' : '',
            onOpen: (): void => {
              this.ruleDraft = normalizedFilter(this.rules) ?? emptyFilter();
              this.move(DetailPage.Filter);
            }
          }).id('hdy-detail-filter')
          if (this.profile.nodes.length > 1 || this.profile.keepTop || this.profile.keepHeader !== undefined) {
            HdySetting({
              icon: $r('sys.symbol.bolt_fill'), label: '保留节点',
              summary: keepLabel(keepSettings(this.profile.keepTop, this.profile.keepHeader)),
              onOpen: (): void => {
                if (this.changed()) {
                  this.hint('请先保存配置更改');
                  return;
                }
                this.move(DetailPage.Keep);
              }
            }).id('hdy-detail-keep')
          }
          HdySetting({
            icon: $r('sys.symbol.paperplane'), label: '分享配置',
            onOpen: (): void => this.move(DetailPage.Share)
          }).id('hdy-detail-share')
          if (this.canEditNodes) {
            if (this.converted) {
              Text('编辑节点后将以 JSON 保存，原格式的注释和其他设置可能丢失。')
                .fontSize(14).fontColor($r('app.color.ui_secondary'))
            }
            HdySetting({
              icon: $r('sys.symbol.list_bullet'), label: '编辑节点',
              summary: this.duplicateCount ? '发现 ' + this.duplicateCount + ' 个重复节点' : '',
              onOpen: (): void => this.move(DetailPage.Nodes)
            }).id('hdy-detail-nodes')
          }
          HdySetting({
            icon: $r('sys.symbol.doc_text'), label: '编辑原文',
            onOpen: (): void => {
              this.draft = this.content;
              this.move(DetailPage.Raw);
            }
          }).id('hdy-detail-raw')
          if (this.profile.remote && this.original !== this.content) {
            Text('下次更新订阅会覆盖本地编辑的节点。').fontColor($r('app.color.ui_secondary')).fontSize(14)
          }
        }
        Button('删除配置文件')
          .id('hdy-detail-remove')
          .width('100%')
          .height(48)
          .fontSize(16)
          .fontColor($r('app.color.ui_error'))
          .backgroundColor(Color.Transparent)
          .onClick((): void => this.onRemove())
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ top: 10, bottom: 18 })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .align(Alignment.Top)
  }

  private cleaning(key: string): boolean {
    return key === 'copies' ? this.cleanCopies : key === 'unsafe' ? this.cleanUnsafe : this.cleanUnreadable;
  }

  @Builder
  problem(key: string, title: string, count: number) {
    Row({ space: 10 }) {
      Checkbox().select(this.cleaning(key)).selectedColor($r('app.color.ui_accent')).hitTestBehavior(HitTestMode.None)
      Text(title).fontSize(16).fontColor($r('app.color.ui_text')).layoutWeight(1)
      Text(count.toString()).fontSize(15).fontColor($r('app.color.ui_secondary'))
    }
    .padding({ left: 10, right: 16 }).height(56).width('100%')
    .id('hdy-clean-' + key)
    .accessibilityGroup(true).accessibilitySelected(this.cleaning(key))
    .enabled(count > 0).opacity(count ? 1 : 0.5)
    .backgroundColor(this.cleaning(key) ? $r('app.color.ui_container') : $r('app.color.ui_surface'))
    .borderRadius(16).animation({ duration: 150, curve: Curve.EaseOut })
    .onClick((): void => {
      if (key === 'copies') {
        this.cleanCopies = !this.cleanCopies;
      } else if (key === 'unsafe') {
        this.cleanUnsafe = !this.cleanUnsafe;
      } else {
        this.cleanUnreadable = !this.cleanUnreadable;
      }
    })
  }

  @Builder
  cleanPage() {
    Column({ space: 10 }) {
      this.problem('copies', '重复节点', this.duplicateCount)
      this.problem('unsafe', '不安全的节点', this.riskyCount)
      this.problem('unreadable', '无法读取的节点', this.brokenCount)
      Text('重复节点只保留第一个。其他节点依赖的前置节点和分组的最后一个成员会保留。')
        .width('100%').fontSize(14).fontColor($r('app.color.ui_secondary'))
      if (this.cleanUnsafe) {
        Text('包括明文传输、使用弱加密或跳过证书验证的节点。')
          .width('100%').fontSize(14).fontColor($r('app.color.ui_secondary'))
      }
      Button('清理').id('hdy-clean-apply').height(48).width('100%').fontSize(16)
        .backgroundColor($r('app.color.ui_accent')).fontColor($r('app.color.ui_control'))
        .enabled(this.cleanCopies || this.cleanUnsafe || this.cleanUnreadable)
        .onClick((): void => this.cleanup())
    }.width('100%').padding({ top: 12, bottom: 12 }).justifyContent(FlexAlign.Start)
  }

  @Builder
  nodes() {
    Column({ space: 10 }) {
      if (this.creating) {
        TextInput({ text: this.label, placeholder: '配置名称（默认使用首个节点名称）' }).id('hdy-create-name')
          .height(46).maxLength(80).onChange((value: string): void => { this.label = value; })
      }
      if (!this.creating || this.canEditNodes) {
        Search({ value: this.query, placeholder: '搜索节点或协议' })
          .height(46)
          .onChange((s: string): void => this.filter(s))
      }
      Row({ space: 8 }) {
        Row() {
          PasteButton({ icon: PasteIconStyle.LINES, text: PasteDescription.PASTE, buttonType: ButtonType.Capsule })
            .iconSize(17).fontSize(15).textIconSpace(5).height(46).width('100%')
            .fontColor($r('app.color.ui_accent')).iconColor($r('app.color.ui_accent'))
            .backgroundColor($r('app.color.ui_container')).id('hdy-detail-append-paste')
            .onClick((_event: ClickEvent, result: PasteButtonOnClickResult): void => {
              if (result === PasteButtonOnClickResult.SUCCESS) {
                this.append(false);
              } else {
                this.hint('未获粘贴授权，请重试');
              }
            })
        }.layoutWeight(1)
        Button('扫码').id('hdy-detail-append-scan').layoutWeight(1).height(46).fontSize(15)
          .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
          .onClick((): void => { this.append(true); })
        Button('清理').id('hdy-detail-deduplicate').layoutWeight(1).height(46).fontSize(15)
          .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
          .enabled(this.duplicateCount + this.riskyCount + this.brokenCount > 0)
          .onClick((): void => {
            this.cleanCopies = this.duplicateCount > 0;
            this.cleanUnsafe = false;
            this.cleanUnreadable = false;
            this.move(DetailPage.Clean);
          })
      }.width('100%')
      if (this.creating && !this.canEditNodes) {
        Button('添加节点').width('100%').height(48).id('hdy-create-add')
          .backgroundColor($r('app.color.ui_accent')).fontColor($r('app.color.ui_control'))
          .onClick((): void => this.editNode())
      } else if (!this.nodeRows.length) {
        Text('没有匹配的节点').fontSize(15).fontColor($r('app.color.ui_secondary'))
      }
      List() {
        ForEach(this.nodeRows.slice(0, this.limit), (row: EditableNode) => {
          ListItem() {
            Row({ space: 12 }) {
              Column({ space: 5 }) {
                Text(row.name || '节点 ' + (row.index + 1))
                  .fontSize(16)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .fontColor($r('app.color.ui_text'))
                Text(row.protocol.toUpperCase() + (this.document.duplicates.has(row.index) ? ' · 重复' : '') +
                  (this.document.unsafe.includes(row.index) ? ' · 不安全' : '') +
                  (this.document.unreadable.includes(row.index) && row.protocol !== '不可读' ? ' · 不可读' : ''))
                  .fontSize(13)
                  .fontColor($r('app.color.ui_secondary'))
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              .constraintSize({ minHeight: 54 }).justifyContent(FlexAlign.Center)
              .id('hdy-detail-node-' + row.index)
              .onClick((): void => this.editNode(row))
              Button({ type: ButtonType.Circle }) {
                SymbolGlyph($r('sys.symbol.more')).fontSize('21vp').fontColor([$r('app.color.ui_text')])
              }.height(44).width(44).backgroundColor(Color.Transparent).accessibilityText('节点操作')
              .id('hdy-detail-menu-' + row.index)
              .bindMenu([
                { value: '编辑', action: (): void => this.editNode(row) },
                { value: '复制节点', action: (): void => this.nodeMenu('copy', row) },
                { value: '分享节点', action: (): void => this.nodeMenu('share', row) },
                { value: '另存为本地配置', action: (): void => this.nodeMenu('local', row) },
                { value: '删除', action: (): void => this.removeNodes(row) }
              ])
            }
            .width('100%')
            .constraintSize({ minHeight: 62 })
          }
        }, (item: EditableNode): string => this.documentVersion + ':' + item.index)
        if (this.nodeRows.length > this.limit) {
          ListItem() {
            Button('显示更多')
              .height(46)
              .width('100%')
              .fontColor($r('app.color.ui_accent'))
              .backgroundColor(Color.Transparent)
              .onClick((): void => { this.limit += 48; })
          }
        }
      }
      .scrollBar(BarState.Off)
      .layoutWeight(1)
      .width('100%')
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  rawEditor() {
    Column({ space: 12 }) {
      if (/^\s*[\[{]/.test(this.draft)) {
        Button('格式化 JSON')
          .id('hdy-detail-format')
          .fontSize(15).padding({ left: 16, right: 16 })
          .height(44)
          .fontColor($r('app.color.ui_accent'))
          .backgroundColor($r('app.color.ui_container'))
          .onClick((): void => {
            try {
              this.draft = formatProfileJson(this.draft);
            } catch {
              this.hint('JSON 格式有误，请检查后再试');
            }
          })
      }
      TextArea({ text: this.draft, placeholder: this.page === DetailPage.Raw ? '配置内容' :
        (this.document.json ? '节点 JSON 对象' : '节点链接') })
        .id('hdy-detail-content')
        .layoutWeight(1)
        .width('100%')
        .padding(14)
        .barState(BarState.Off)
        .enableAutoFill(false)
        .fontSize(14)
        .fontFamily('monospace')
        .backgroundColor($r('app.color.ui_surface'))
        .borderRadius(16)
        .onChange((s: string): void => { this.draft = s; })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .height('100%')
  }

  @Builder
  nodeEditor() {
    Column({ space: 10 }) {
      if (this.structured) {
        HdyProtocolForm({ form: this.nodeForm, onSource: (): void => this.nodeSource(),
          onPicking: (active: boolean): void => { this.selectingProtocol = active; } }).layoutWeight(1)
      } else {
        Column() {
          this.rawEditor()
        }.width('100%').layoutWeight(1)
      }
      if (this.current) {
        Button('删除节点')
          .id('hdy-detail-delete-node')
          .fontSize(15)
          .height(44)
          .fontColor($r('app.color.ui_error'))
          .backgroundColor(Color.Transparent)
          .onClick((): void => {
            if (this.current) {
              this.removeNodes(this.current);
            }
          })
      }
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Column({ space: 10 }) {
      if (this.page !== DetailPage.Keep) {
        this.header()
      }
      Stack() {
        if (this.loading) {
          LoadingProgress().width(32).height(32).color($r('app.color.ui_accent'))
        } else if (this.failed) {
          Column({ space: 14 }) {
            Text('无法读取配置').fontColor($r('app.color.ui_secondary'))
            Button('重试')
              .height(44).fontSize(15).padding({ left: 16, right: 16 })
              .fontColor($r('app.color.ui_accent')).backgroundColor($r('app.color.ui_container'))
              .onClick((): void => { this.load(); })
          }
        } else if (this.page === DetailPage.NodeShare && !this.restricted) {
          HdyProfileShare({ name: this.shareName, source: '', content: this.shareBody, nodeOnly: true })
        } else if (this.page === DetailPage.Clean) {
          this.cleanPage()
        } else if (this.page === DetailPage.Share && this.restricted && this.ciphertext) {
          HdyProfileShare({ name: this.label, source: '', content: this.ciphertext, sealedOnly: true })
        } else if (this.page === DetailPage.Share && !this.restricted) {
          HdyProfileShare({ name: this.label, source: this.source, content: this.content })
        } else if (this.page === DetailPage.Filter) {
          HdyProfileFilter({ profileId: this.profile.id, draft: $ruleDraft })
        } else if (this.page === DetailPage.Keep) {
          HdyKeepTop({ profile: this.profile, onBack: (): void => this.move(DetailPage.Profile), onKeep: this.onKeep })
        } else if (this.page === DetailPage.Raw) {
          this.rawEditor()
        } else if (this.page === DetailPage.Nodes) {
          this.nodes()
        } else if (this.page === DetailPage.Node) {
          this.nodeEditor()
        } else {
          this.overview()
        }
      }
      .enabled(!this.busy && !this.saving)
      .width('100%')
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
  }
}
