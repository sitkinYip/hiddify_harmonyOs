import { VpnProfile } from '../profiles/ProfileStore';

export function displaySize(bytes: number): string {
  const units: string[] = ['B', 'KB', 'MB', 'GB', 'TB'];
  let size = Math.max(0, bytes);
  let index = 0;
  while (size >= 1024 && index < units.length - 1) {
    size /= 1024;
    index++;
  }
  return `${size.toFixed(index === 0 ? 0 : 1)} ${units[index]}`;
}

@Component
export struct HdyProfileCard {
  @Prop profile: VpnProfile;
  @Prop busy: boolean;
  @Prop refreshing: boolean = false;
  @Prop outcome: number = 0;
  @Prop canOpen: boolean = false;
  @Prop main: boolean = false;
  @Prop active: boolean = false;
  @State private pressed: boolean = false;
  onSelect: () => void = (): void => {};
  onRefresh: () => void = (): void => {};
  onPin: () => void = (): void => {};
  onEdit: () => void = (): void => {};
  onCopy: () => void = (): void => {};
  onShare: () => void = (): void => {};
  onRemove: () => void = (): void => {};

  private expiry(): string {
    const date = new Date(this.profile.expire * 1000);
    return `${date.getFullYear()}/${date.getMonth() + 1}/${date.getDate()} 到期`;
  }

  @Builder
  actions() {
    Menu() {
      MenuItem({ content: this.profile.pinned ? '取消置顶' : '置顶' })
        .id('hdy-profile-pin').onClick((): void => this.onPin())
      if (this.profile.remote) {
        MenuItem({ content: '更新' }).id('hdy-profile-sync').onClick((): void => this.onRefresh())
      }
      if (!this.profile.protectedConfig) {
        MenuItem({ content: '分享' }).id('hdy-profile-share').onClick((): void => this.onShare())
      }
      MenuItem({ content: '编辑' }).id('hdy-profile-edit').onClick((): void => this.onEdit())
      if (!this.profile.protectedConfig) {
        MenuItem({ content: '另存副本' }).id('hdy-profile-copy').onClick((): void => this.onCopy())
      }
      MenuItem({ content: '删除' }).id('hdy-profile-remove')
        .contentFontColor($r('app.color.ui_error')).onClick((): void => this.onRemove())
    }
  }

  build() {
    Row() {
      Column({ space: 6 }) {
        Row({ space: 6 }) {
          if (this.active && !this.main) {
            SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
              .fontSize('19vp')
              .fontColor([$r('app.color.ui_accent')])
          }
          Text(this.profile.name)
            .fontColor($r('app.color.ui_text'))
            .fontWeight(FontWeight.Medium)
            .fontSize(16)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1)
          if (this.profile.pinned && !this.main) {
            SymbolGlyph($r('sys.symbol.pin_fill')).fontSize('15vp').fontColor([$r('app.color.ui_accent')])
          }
          if (this.main) {
            SymbolGlyph($r('sys.symbol.chevron_down'))
              .fontSize('14vp')
              .fontColor([$r('app.color.ui_secondary')])
          }
        }
        if (this.profile.total > 0) {
          Progress({
            value: Math.min(this.profile.total, this.profile.upload + this.profile.download),
            total: this.profile.total,
            type: ProgressType.Linear
          })
            .width('100%')
            .color($r('app.color.ui_accent'))
            .backgroundColor($r('app.color.ui_divider'))
          Text(displaySize(this.profile.upload + this.profile.download) + ' / ' + displaySize(this.profile.total))
            .fontSize(12)
            .fontColor($r('app.color.ui_secondary'))
        }
        if (!this.main && this.profile.lastFailure) {
          Text(this.profile.lastFailure)
            .fontSize(12).fontColor($r('app.color.ui_error')).maxLines(2)
        }
        if (this.profile.expire > 0) {
          Text(this.expiry())
            .fontSize(12)
            .fontColor($r('app.color.ui_secondary'))
        } else if (this.profile.total <= 0) {
          Text(`${this.profile.nodes.length} 个节点`)
            .fontSize(12)
            .fontColor($r('app.color.ui_secondary'))
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .padding({ top: 12, bottom: 12, left: 14, right: 6 })
      .id(this.main ? 'hdy-profile-current' : 'hdy-profile-option')
      .borderRadius(15)
      .backgroundColor(this.pressed ? $r('app.color.ui_container') : Color.Transparent)
      .animation({ duration: this.pressed ? 70 : 170, curve: Curve.EaseOut })
      .accessibilityGroup(true)
      .accessibilityText((this.main ? '切换配置文件，' : (this.active ? '已选，' : '')) + this.profile.name)
      .enabled(!this.busy || this.canOpen)
      .onTouch((event: TouchEvent): void => {
        if (event.type !== TouchType.Move) {
          this.pressed = event.type === TouchType.Down;
        }
      })
      .onClick((): void => this.onSelect())
      if (this.profile.remote) {
        Button({ type: ButtonType.Circle }) {
          if (this.refreshing) {
            LoadingProgress()
              .id('hdy-refresh-loading')
              .width(22)
              .height(22)
              .color($r('app.color.ui_accent'))
              .transition(TransitionEffect.OPACITY)
          } else if (this.outcome !== 0) {
            SymbolGlyph(this.outcome > 0 ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.xmark_circle_fill'))
              .id(this.outcome > 0 ? 'hdy-refresh-ok' : 'hdy-refresh-failed')
              .fontSize('22vp')
              .fontColor([this.outcome > 0 ? $r('app.color.ui_accent') : $r('app.color.ui_error')])
          } else {
            SymbolGlyph($r('sys.symbol.arrow_clockwise'))
              .fontSize('20vp')
              .fontColor([$r('app.color.ui_secondary')])
          }
        }
        .id(this.main ? 'hdy-refresh-current' : 'hdy-refresh-profile')
        .width(44)
        .height(44)
        .backgroundColor(this.refreshing ? $r('app.color.ui_selected') : Color.Transparent)
        .accessibilityText(this.refreshing ? '正在更新订阅' : '更新订阅')
        .enabled(!this.busy)
        .onClick((): void => this.onRefresh())
      }
      if (!this.main) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.more'))
            .fontSize('19vp')
            .fontColor([$r('app.color.ui_secondary')])
        }
        .width(44)
        .height(44)
        .backgroundColor(Color.Transparent)
        .id('hdy-profile-more')
        .accessibilityText('配置文件选项')
        .enabled(!this.busy)
        .bindMenu(this.actions())
      }
    }
    .width('100%')
    .padding({ right: 6 })
    .backgroundColor(this.active && !this.main ? $r('app.color.ui_selected') : $r('app.color.ui_surface'))
    .borderRadius(15)
  }
}
