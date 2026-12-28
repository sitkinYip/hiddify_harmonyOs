// Run with the DevEco Node environment. Simulate the order of ArkUI callbacks,
// including finger release after the VPN status has already changed.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require(path.join(process.env.DEVECO_SDK_HOME,
  'default/openharmony/ets/build-tools/ets-loader/node_modules/typescript'));
const source = fs.readFileSync(path.resolve(__dirname,
  '../entry/src/main/ets/components/HdyConnectionButton.ets'), 'utf8');
const timing = source.slice(source.indexOf('const HOLD_MS'), source.indexOf('const FLAT_BUTTON'));
const methods = source.slice(source.indexOf('  private trackHold('), source.indexOf('  private ink('));
const js = ts.transpileModule(timing + 'class Button {\n' + methods + '\n}', {
  compilerOptions: { target: ts.ScriptTarget.ES2021 }
}).outputText;
const touch = { Down:0, Move:1, Up:2, Cancel:3 };
const input = { KEY:4, TouchScreen:2 };
const Button = new Function('TouchType', 'SourceType', 'Curve', 'tapFeedback', js + '\nreturn Button;')(
  touch, input, { Linear:'linear', EaseOut:'out' }, () => {});
assert.match(source, /LongPressGesture\(\{ repeat: false, duration: HOLD_MS \}\)\s*\.onAction\(\(\): void => this.confirmHold\(\)\)/);

function fixture(motion = true) {
  const animations = [], calls = [];
  const button = Object.assign(new Button(), {
    hold:true, motion, attempt:0, progress:0, fading:false,
    getUIContext: () => ({ animateTo(options, apply) { animations.push(options); apply(); } }),
    onToggle() {
      calls.push('toggle');
      button.hold = false;
      button.holdChanged();
    },
    onHoldHint() { calls.push('hint'); }
  });
  const point = (id, x) => ({ id, windowX:x, windowY:10 });
  function send(type, x = 10, fingers = [1]) {
    button.trackHold({ type, touches:fingers.map(id => point(id, x)) });
  }
  return {button, animations, calls, send};
}

for (const motion of [true, false]) {
  const {button, animations, calls, send} = fixture(motion);
  send(touch.Down);
  send(touch.Move, 13);
  assert.equal(animations[0].delay + animations[0].duration, 1500);
  assert.equal(animations[0].curve, 'linear');
  assert.deepEqual(calls, []);
  button.confirmHold();
  assert.deepEqual(calls, ['toggle'], 'the gesture dispatches without waiting for animation completion');
  const fade = animations[1];
  assert.equal(fade.duration > 0, motion);
  assert.equal(button.fading, true);
  send(touch.Up);
  button.tap(input.TouchScreen);
  button.confirmHold();
  assert.equal(button.progress, 100, 'do not rewind on release after success');
  assert.equal(animations.length, 2);
  fade.onFinish();
  assert.equal(button.progress, 0);
  assert.deepEqual(calls, ['toggle']);
  send(touch.Down);
  send(touch.Up);
  button.tap(input.TouchScreen);
  assert.deepEqual(calls, ['toggle', 'toggle'], 'a new tap remains usable');
}

for (const cancel of [
  ({send}) => send(touch.Move, 18), ({send}) => send(touch.Cancel),
  ({send}) => send(touch.Down, 10, [1, 2]), ({send}) => send(touch.Move, 10, [2]),
  ({button}) => { button.hold = false; button.holdChanged(); button.hold = true; },
  ({button}) => button.aboutToDisappear()
]) {
  const f = fixture();
  f.send(touch.Down);
  cancel(f);
  f.button.confirmHold();
  f.send(touch.Up);
  f.button.tap(input.TouchScreen);
  assert.equal(f.button.progress, 0);
  assert.deepEqual(f.calls, []);
}

{
  const {button, animations, calls, send} = fixture();
  send(touch.Down);
  send(touch.Up);
  button.confirmHold();
  button.tap(input.TouchScreen);
  assert.equal(button.progress, 0);
  assert.deepEqual(calls, ['hint']);
  send(touch.Down);
  button.confirmHold();
  const fade = animations.at(-1);
  send(touch.Up);
  button.hold = true;
  send(touch.Down);
  fade.onFinish();
  assert.equal(button.progress, 100, 'previous fade must not reset the next gesture');
  assert.equal(button.fading, false);
  button.confirmHold();
  assert.deepEqual(calls, ['hint', 'toggle', 'toggle']);
}
console.log('PASS 1.5 s hold, handoff, single dispatch, release, cancellation, interruption and reduced motion');
