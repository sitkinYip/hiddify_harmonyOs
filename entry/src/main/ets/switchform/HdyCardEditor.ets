import { common } from '@kit.AbilityKit';
import { formInfo, formProvider } from '@kit.FormKit';
import { HdySetting } from '../settings/SettingsWidgets';
import { useEnglish } from '../settings/Experience';
import { CARD_ACTIONS, CARD_OPTIONS, readTicket } from './SystemActions';
import { cardButtonLimit, cardSize, defaultCardPreferences, CardPreferences, readCardPreferences, saveCardPreferences }
  from './CardPreferences';
import { desktopSession } from './DesktopSession';

@Component
export struct HdyCardEditor {
  @Prop @Watch('chooseInitial') initial: string = '';
  @StorageProp('hdyLanguage') private language: string = 'system';
  @State private items: formInfo.RunningFormInfo[] = [];
  @State private selected: number = -1;
  @State private prefs: CardPreferences = defaultCardPreferences();
  @State private status: string = '';
  private ticket: string = '';
  private active: boolean = false;

  aboutToAppear(): void {
    this.active = true;
    this.load();
  }

  aboutToDisappear(): void {
    this.active = false;
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private text(zh: string, en: string): string {
    return useEnglish(this.language) ? en : zh;
  }

  private async load(): Promise<void> {
    try {
      const cards = await formProvider.getPublishedRunningFormInfos();
      if (this.active) {
        this.items = cards.filter((item: formInfo.RunningFormInfo): boolean =>
          item.formName === 'HiddifySwitch' && !!readTicket(this.context(), item.formId));
        this.chooseInitial();
      }
    } catch {
      if (this.active) {
        this.status = this.text('无法读取桌面卡片', 'Could not load cards');
      }
    }
  }

  private chooseInitial(): void {
    if (!this.items.length) {
      this.selected = -1;
      this.status = this.text('长按桌面的 Hiddify 图标，添加服务卡片。', 'Hold the Hiddify icon on the home screen to add a card.');
      return;
    }
    const match = this.items.findIndex((item: formInfo.RunningFormInfo): boolean => item.formId === this.initial);
    this.choose(match < 0 ? 0 : match);
  }

  private choose(index: number): void {
    const id = this.items[index].formId;
    this.selected = index;
    this.ticket = readTicket(this.context(), id);
    this.prefs = readCardPreferences(this.context(), id, this.ticket);
    this.status = '';
  }

  private change(buttons: string[], details: boolean, hideNode: boolean): void {
    const next: CardPreferences = { buttons: buttons, details: details, hideNode: hideNode };
    try {
      const id = this.items[this.selected].formId;
      saveCardPreferences(this.context(), id, this.ticket, next);
      this.prefs = next;
      this.status = '';
      desktopSession.refreshCards(id);
    } catch {
      this.status = this.text('未能保存，请重新打开卡片设置', 'Could not save. Reopen card settings.');
    }
  }

  private move(index: number, by: number): void {
    const next = this.prefs.buttons.slice();
    if (index + by < 0 || index + by >= next.length) {
      return;
    }
    next.splice(index + by, 0, next.splice(index, 1)[0]);
    this.change(next, this.prefs.details, this.prefs.hideNode);
  }

  private limit(): number {
    return cardButtonLimit(this.items[this.selected].dimension);
  }

  private caption(card: formInfo.RunningFormInfo, i: number): string {
    return cardSize(card.dimension) + (this.items.length > 1 ? '  ·  ' + (i + 1) : '');
  }

  @Builder
  selectItem() {
    Menu() {
      ForEach(this.items, (item: formInfo.RunningFormInfo, index: number) => {
        MenuItem({ content: this.caption(item, index) }).selected(this.selected === index).selectIcon(true)
          .onClick((): void => this.choose(index))
      }, (item: formInfo.RunningFormInfo): string => item.formId)
    }
  }

  @Builder
  moveButton(index: number, step: number) {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph(step < 0 ? $r('sys.symbol.arrow_up') : $r('sys.symbol.arrow_down'))
        .fontSize('17vp').fontColor([$r('app.color.ui_accent')])
    }.width(44).height(44).backgroundColor(Color.Transparent)
      .enabled(index + step >= 0 && index + step < this.prefs.buttons.length)
      .accessibilityText(step < 0 ? this.text('上移', 'Move up') : this.text('下移', 'Move down'))
      .onClick((): void => this.move(index, step))
  }

  build() {
    Column() {
      if (this.status) {
        Text(this.status).fontSize(15).fontColor($r('app.color.ui_secondary')).padding({ top: 12, bottom: 12 })
      }
      if (this.selected >= 0) {
        Row({ space: 12 }) {
          Text(this.caption(this.items[this.selected], this.selected)).fontSize(18).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.ui_text')).layoutWeight(1)
          if (this.items.length > 1) {
            SymbolGlyph($r('sys.symbol.chevron_down')).fontSize('16vp').fontColor([$r('app.color.ui_secondary')])
          }
        }.height(52).width('100%').padding({ left: 16, right: 16 }).borderRadius(18)
        .backgroundColor($r('app.color.ui_surface')).bindMenu(this.selectItem)
        if (this.items[this.selected].dimension !== 1) {
          HdySetting({ label: this.text('显示节点名称', 'Show proxy name'), icon: $r('sys.symbol.network_acceleration'),
            switchRow: true, checked: !this.prefs.hideNode,
            onSwitch: (value: boolean): void => this.change(this.prefs.buttons, this.prefs.details, !value) })
          HdySetting({ label: this.text('显示订阅名和用量', 'Show profile and usage'), icon: $r('sys.symbol.doc_text'),
            switchRow: true, checked: this.prefs.details,
            onSwitch: (value: boolean): void => this.change(this.prefs.buttons, value, this.prefs.hideNode) })
            .id('hdy-card-privacy')
        }
        Text(this.text('快捷按钮', 'Shortcut buttons') + '  ' + this.prefs.buttons.length + ' / ' + this.limit())
          .fontSize(14).fontColor($r('app.color.ui_accent')).margin({ top: 18, bottom: 10 })
        ForEach(this.prefs.buttons.concat(CARD_ACTIONS.filter((key: string): boolean => !this.prefs.buttons.includes(key))),
          (key: string, index: number) => {
            Row() {
              HdySetting({ label: this.text(CARD_OPTIONS[key].zh, CARD_OPTIONS[key].en),
                icon: $r('sys.symbol.slider_horizontal_2'), switchRow: true, checked: this.prefs.buttons.includes(key),
                onSwitch: (value: boolean): void => {
                  const next = value ? this.prefs.buttons.concat([key]) :
                    this.prefs.buttons.filter((action: string): boolean => action !== key);
                  if (!value || next.length <= this.limit()) {
                    this.change(next, this.prefs.details, this.prefs.hideNode);
                  }
                } }).layoutWeight(1).enabled(this.prefs.buttons.includes(key) || this.prefs.buttons.length < this.limit())
                .id('hdy-card-action-' + key)
              if (this.prefs.buttons.includes(key) && this.prefs.buttons.length > 1) {
                this.moveButton(index, -1)
                this.moveButton(index, 1)
              }
            }.width('100%')
          }, (key: string, index: number): string => key + '-' + index)
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
