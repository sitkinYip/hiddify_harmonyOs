// Custom-content Buttons don't get ArkUI's text-button padding. Keep the
// insets inside the label so a menu trigger and a regular action lay out alike.
@Builder
export function actionLabel(icon: Resource, title: string, color: Resource, compact: boolean) {
  Row({ space: 6 }) {
    SymbolGlyph(icon)
      .fontSize(compact ? '18vp' : '20vp')
      .fontColor([color])
      .accessibilityLevel('no')
    Text(title)
      .maxLines(1)
      .minFontSize(12)
      .maxFontSize(compact ? 14 : 16)
      .maxFontScale(1.35)
      .fontWeight(FontWeight.Medium)
      .fontColor(color)
      .flexShrink(1)
  }
  .width('100%')
  .padding({ left: compact ? 10 : 14, right: compact ? 10 : 14 })
  .justifyContent(FlexAlign.Center)
  .alignItems(VerticalAlign.Center)
}
