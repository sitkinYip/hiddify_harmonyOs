import { UIContext } from '@kit.ArkUI';

// Invoke only from onClick, after ArkUI resolves taps against parent scrolling.
// Animate the visual state only. Never delay or replay the actual command.
export function tapFeedback(ui: UIContext, setActive: (value: boolean) => void): void {
  try {
    ui.keyframeAnimateTo({}, [
      { duration: 55, curve: Curve.EaseOut, event: (): void => setActive(true) },
      { duration: 135, curve: Curve.EaseOut, event: (): void => setActive(false) }
    ]);
  } catch {
    // A closing window must not leave a highlight or swallow the tap.
    setActive(false);
  }
}
