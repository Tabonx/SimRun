// check: app=SUI timeout=180
// swiftui.js — drives the SwiftUI test app (a List with a stepper, a text field, a toggle and navigation links) through
// `skyroom eval`; exits 1 at the first step that fails. Start from a fresh launch:
//
//   skyroom run build/apps/SUI.app &
//   skyroom eval SUI -f tests/checks/swiftui.js   (or: make check CHECK=swiftui)

const step = async (name, f) => {
  const t = Date.now();
  await f();
  console.log(`ok  ${name} (${Date.now() - t} ms)`);
};

await step('reading order: navigation bar, then each section header before its rows', async () => {
  const lines = (await app.snapshot()).split('\n');
  const at = s => lines.findIndex(l => l.includes(s));
  if (!(at('navigationBar') === 0 && at('"Counter"') < at('Increment') && at('Increment') < at('"Rows"') && at('"Rows"') < at('"Row 0"'))) {
    throw new Error(`unexpected order:\n${lines.join('\n')}`);
  }
});

await step('stepper buttons', async () => {
  await app.getByTestId('Increment').tap();
  await app.getByTestId('Increment').tap();
  await app.getByTestId('Decrement').tap();
  await expect(app.getByTestId('Increment')).toHaveValue('1');
});

await step('toggle (taps its switch, not the middle of its row)', async () => {
  const toggle = app.getByRole('switch', { name: 'A toggle' });
  await expect(toggle).toHaveValue('on');
  await toggle.tap();
  await expect(toggle).toHaveValue('off');
  await toggle.tap();
  await expect(toggle).toHaveValue('on');
});

await step('a finger down and up at once, on a main thread that is busy', async () => {
  const toggle = app.getByRole('switch', { name: 'A toggle' });
  for (const [busy, value] of [[0, 'off'], [0.1, 'on'], [0, 'off'], [0.1, 'on']]) {
    setTimeout(() => objc.send(objc.class('NSThread'), 'sleepForTimeInterval:', busy), 0);
    await toggle.longPress({ duration: 0 });
    await expect(toggle).toHaveValue(value);
  }
  const { x, y } = (await toggle.info()).tapPoint;
  for (const value of ['off', 'on']) {   // busy once UIKit has the touch
    const tap = app.tap(x, y);
    await sleep(3);
    objc.send('NSThread', 'sleepForTimeInterval:', 0.1);
    await tap;
    await expect(toggle).toHaveValue(value);
  }
});

await step('text field', async () => {
  await app.getByRole('textbox').fill('typed by swiftui.js');
  await expect(app.getByRole('textbox')).toHaveValue('typed by swiftui.js');
  await expect(app.getByRole('textbox')).toBeFocused();
});

await step('a text field that does not take the focus is tapped once', async () => {
  const window = objc.send(objc.send('UIApplication', 'sharedApplication'), 'keyWindow');
  objc.send(window, 'endEditing:', true);
  await app.waitForIdle();
  const field = app.getByRole('textbox');
  const { x, y } = (await field.info()).tapPoint;
  const view = objc.send(window, 'hitTest:withEvent:', { x, y }, null);
  const taps = objc.send('NSCountedSet', 'set');
  const tap = objc.send(objc.send('UITapGestureRecognizer', 'alloc'), 'initWithTarget:action:', taps, 'addObject:');
  objc.send(window, 'addGestureRecognizer:', tap);
  objc.send(view, 'setUserInteractionEnabled:', false);
  const error = await field.fill('x', { timeout: 2000 }).then(() => 'filled', e => e.message);
  objc.send(view, 'setUserInteractionEnabled:', true);
  objc.send(window, 'removeGestureRecognizer:', tap);
  expect(error).toContain("didn't get keyboard focus");
  expect(Number(objc.send(taps, 'countForObject:', tap))).toBe(1);
});

await step('navigation link and back', async () => {
  await app.getByRole('button', { name: 'Row 3' }).tap();
  await expect(app.getByText('Detail 3')).toBeVisible();
  await app.getByTestId('BackButton').tap();
  await expect(app.getByText('Detail 3')).toBeHidden();
});

await step('back from the edge, with a finger that jumps as on a busy main thread', async () => {
  await app.getByRole('button', { name: 'Row 3' }).tap();
  await expect(app.getByText('Detail 3')).toBeVisible();
  await app.swipe(2, 500, 380, 500, { duration: 48 });
  await expect(app.getByText('Detail 3')).toBeHidden();
});

return 'all steps passed';
