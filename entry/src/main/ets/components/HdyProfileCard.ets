import { VpnProfile } from '../profiles/ProfileStore';
import { noQuotaLimit, quotaStatus, quotaWarning, updatedAgo } from '../profiles/ProfileQuota';
import { tapFeedback } from './TapFeedback';
import { useEnglish } from '../settings/Experience';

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
  @StorageProp('hdyLanguage') private language: string = 'system';
  @Prop profile: VpnProfile;
  @Prop busy: boolean;
  @Prop refreshing: boolean = false;
  @Prop outcome: number = 0;
  @Prop canOpen: boolean = false;
  @Prop main: boolean = false;
  @Prop upgrades: number = 0;
  @Prop active: boolean = false;
  @State private pressed: boolean = false;
  onSelect: () => void = (): void => {};
  onRefresh: () => void = (): void => {};
  onPin: () => void = (): void => {};
  onEdit: () => void = (): void => {};
  onCopy: () => void = (): void => {};
  onShare: () => void = (): void => {};
  onRemove: () => void = (): void => {};

  private text(zh: string, en: string): string {
    return useEnglish(this.language) ? en : zh;
  }

  private allowance(): string {
    if (this.profile.serverless) {
      return this.text('无服务器直连 · 使用本机出口', 'Direct · Uses this device’s IP');
    }
    const used = displaySize(this.profile.upload + this.profile.download);
    if (noQuotaLimit(this.profile)) {
      return used + this.text(' / 不限量', ' / Unlimited');
    }
    const count = this.profile.nodes.length;
    return this.profile.total ? used + ' / ' + displaySize(this.profile.total) :
      count + this.text(' 个节点', count === 1 ? ' node' : ' nodes');
  }

  private expiry(): string {
    return quotaStatus(this.profile, Date.now(), useEnglish(this.language));
  }

  private upgradeMessage(): string {
    return this.text(this.upgrades + ' 个节点的服务器需升级',
      'Server update needed for ' + this.upgrades + (this.upgrades === 1 ? ' node' : ' nodes'));
  }

  private updateFailure(): string {
    const detail = this.profile.lastFailure ?? '';
    const status = detail.match(/\bHTTP [1-5]\d\d\b/);
    return this.text(detail, (status ? status[0] : 'Update failed') + '. Previous profile kept.');
  }

  private profileDescription(): string {
    const prefix = this.main ? this.text('切换配置文件，', 'Switch profile, ') :
      (this.active ? this.text('已选，', 'Selected, ') : '');
    const parts: string[] = [this.profile.name, this.allowance(), this.expiry()];
    if (this.upgrades > 0) {
      parts.push(this.upgradeMessage());
    }
    if (!this.main && this.profile.lastFailure) {
      parts.push(this.updateFailure());
    }
    return prefix + parts.filter((s: string): boolean => !!s).join(this.text('，', ', '));
  }

  private refreshDescription(): string {
    if (this.refreshing) {
      return this.text('正在更新订阅', 'Updating subscription');
    }
    if (this.outcome !== 0) {
      return this.outcome > 0 ? this.text('订阅已更新', 'Subscription updated') :
        this.text('更新失败，点按重试', 'Update failed. Tap to retry.');
    }
    return this.text('更新订阅', 'Update subscription');
  }

  @Builder
  actions() {
    Menu() {
      MenuItem({ content: this.profile.pinned ? this.text('取消置顶', 'Unpin') : this.text('置顶', 'Pin') })
        .id('hdy-profile-pin').onClick((): void => this.onPin())
      if (this.profile.remote) {
        MenuItem({ content: this.text('更新', 'Update') }).id('hdy-profile-sync').onClick((): void => this.onRefresh())
      }
      MenuItem({ content: this.profile.protectedConfig ? this.text('分享密文', 'Share encrypted profile') :
        this.text('分享', 'Share') })
        .id('hdy-profile-share').onClick((): void => this.onShare())
      MenuItem({ content: this.text('编辑', 'Edit') }).id('hdy-profile-edit').onClick((): void => this.onEdit())
      if (!this.profile.protectedConfig) {
        MenuItem({ content: this.text('另存副本', 'Save a copy') }).id('hdy-profile-copy').onClick((): void => this.onCopy())
      }
      MenuItem({ content: this.text('删除', 'Delete') }).id('hdy-profile-remove')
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
          if (!this.main && this.profile.remote && this.profile.updatedAt > 0) {
            Text(updatedAgo(this.profile.updatedAt, Date.now(), useEnglish(this.language)))
              .id('hdy-profile-updated').fontSize(12).maxLines(1).maxFontScale(1.3)
              .fontColor($r('app.color.ui_secondary'))
          }
          if (this.main) {
            SymbolGlyph($r('sys.symbol.chevron_down'))
              .fontSize('14vp')
              .fontColor([$r('app.color.ui_secondary')])
          }
        }
        if (this.upgrades > 0) {
          Text(this.upgradeMessage()).fontColor($r('app.color.ui_error')).fontSize(12)
        }
        if (this.profile.total > 0 && !noQuotaLimit(this.profile)) {
          Progress({
            value: Math.min(this.profile.total, this.profile.upload + this.profile.download),
            total: this.profile.total,
            type: ProgressType.Linear
          })
          .width('100%')
          .color(quotaWarning(this.profile, Date.now()) ? $r('app.color.ui_error') : $r('app.color.ui_accent'))
            .backgroundColor($r('app.color.ui_divider'))
        }
        Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
          Text(this.allowance()).fontSize(12).fontColor($r('app.color.ui_secondary')).padding({ right: 6 })
          if (this.expiry()) {
            Text(this.expiry()).id('hdy-profile-status').fontSize(12)
              .fontColor(quotaWarning(this.profile, Date.now()) ? $r('app.color.ui_error') : $r('app.color.ui_secondary'))
          }
        }.width('100%')
        if (!this.main && this.profile.lastFailure) {
          Text(this.updateFailure())
            .fontSize(12).fontColor($r('app.color.ui_error')).maxLines(2)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .padding({ top: 12, bottom: 12, left: 14, right: 6 })
      .id(this.main ? 'hdy-profile-current' : 'hdy-profile-option')
      .borderRadius(15)
      .backgroundColor(this.pressed ? $r('app.color.ui_container') : Color.Transparent)
      .accessibilityGroup(true)
      .accessibilityText(this.profileDescription())
      .enabled(!this.busy || this.canOpen)
      .onClick((): void => {
        tapFeedback(this.getUIContext(), (active: boolean): void => { this.pressed = active; });
        this.onSelect();
      })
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
        .accessibilityText(this.refreshDescription())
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
        .accessibilityText(this.text('配置文件选项', 'Profile options'))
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
