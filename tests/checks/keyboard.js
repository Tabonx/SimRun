// check: app=KeyboardTest timeout=180 env=TEXTINPUT_BLINK=1
// check: covers=src/sim/shims/app/backboard/keyboard.m,src/sim/shims/app/keyboard/,src/sim/shims/app/textinput/,src/host/skyroomd/sim2host/pasteboardhost
// check: covers=src/script/js/keyboard.js
// An iPhone with a hardware keyboard: focusing a text field brings up no keyboard, no inset and nothing that takes the
// touches below it, while the app's own inputView and inputAccessoryView show and work. The numbers are the Simulator's,
// iPhone 17 Pro on iOS 26.5 and iPhone 18 Pro on iOS 27.2 with the hardware keyboard connected. Then the on-screen one.
const field = name => app.getByTestId(name);
const button = name => app.getByRole('button', { name });
const focus = async (name, guide) => {
  await field(name).tap();
  await expect(field(name)).toBeFocused();
  await expect(app.getByTestId('status')).toHaveText(new RegExp(`^guide ${guide},`));
};

// before any key is pressed: the first hardware key makes UIKit put the keyboard away by itself
await focus('plain', 34);
await app.waitForTimeout(1000);   // or the next tap would make it a double tap
await focus('plain', 34);
await expect(app.getByRole('key')).toHaveCount(0);
await button('Bottom').tap();
await expect(app.getByTestId('taps')).toHaveText('1 taps');
await field('plain').fill('typed');
await button('Bottom').tap();
await expect(app.getByTestId('taps')).toHaveText('2 taps');
await expect(field('plain')).toHaveValue('typed');

await expect(app.getByRole('key')).toHaveCount(0);

await focus('inputView', 240);
await button('Insert 7').tap();
await expect(field('inputView')).toHaveValue('7');

await focus('both', 290);
await button('Insert 7').tap();
await expect(field('both')).toHaveValue('7');

// UIKit reads them again when one changes, as happens soon after the first start in a new data folder
const impl = objc.send('UIKeyboardImpl', 'activeInstance');
const readPreferences = async () => {
  objc.send(impl, 'defaultsDidChange');
  while (objc.send(impl, 'updatingPreferences')) {
    await app.waitForTimeout(50);
  }
};
await readPreferences();

// last: right after a plain field, iOS 27.2's layout guide leaves the accessory out, in the Simulator too
await focus('accessory', 50);
await button('Done').tap();
await expect(field('accessory')).not.toBeFocused();
await expect(button('Done')).toHaveCount(0);

await focus('plain', 34);
await app.press('x');
await expect(field('plain')).toHaveValue('typedx');
await button('Bottom').tap();
await expect(app.getByTestId('taps')).toHaveText('3 taps');
// the cursor blinks on, which is no reason for waitForIdle to wait
if (!await app.waitForIdle({ quiet: 1200, timeout: 6000 })) {
  throw new Error('waitForIdle waits for the text cursor');
}

const key = name => app.getByRole('key', { name, exact: true });
objc.send(impl, 'toggleSoftwareKeyboard');
await expect(key('q')).toBeVisible();
await readPreferences();
await expect(key('q')).toBeVisible();
objc.send(impl, 'toggleSoftwareKeyboard');
await expect(app.getByRole('key')).toHaveCount(0);

await app.set({ keyboard: 'software' });
await key('q').tap();
await expect(field('plain')).toHaveValue('typedxq');
let typed = 'typedxq';
for (const letter of 'wertyuio') {
  await key(letter).tap();
  typed += letter;
  expect(await field('plain').value()).toBe(typed);   // at once: the tap waits for its letter
}
const { x, y, width, height } = await key('p').boundingBox();
const tapWhileHeld = seconds => {   // app.tap, as a locator waits for the keyboard before it taps
  objc.send('Probe', 'holdKeyboardFor:', seconds);
  return app.tap(x + width / 2, y + height / 2);
};
await tapWhileHeld(4);
expect(await field('plain').value()).toBe(typed + 'p');
app.setDefaultTimeout(500);
const late = await tapWhileHeld(6).catch(String);
app.setDefaultTimeout(20000);
expect(late).toContain('still handling the input after 500 ms');
await expect(field('plain')).toHaveValue(typed + 'pp');
await expect(key('Dictate')).toHaveCount(1);

// an action's own longer timeout counts for the app's handling too
await field('plain').fill('');
const defaults = objc.send('NSUserDefaults', 'standardUserDefaults');
objc.send(defaults, 'setDouble:forKey:', 4, 'hold');
app.setDefaultTimeout(500);
await key('a').tap({ timeout: 20000 });
await expect(field('plain')).toHaveValue('a');
app.setDefaultTimeout(20000);

const version = parseFloat(objc.send(objc.send('UIDevice', 'currentDevice'), 'systemVersion'));
const portrait = version >= 27 ? 328 : 335;
const landscape = version >= 27 ? 224 : 208;
await expect(app.getByTestId('status')).toHaveText(`guide ${portrait}, notified ${portrait}`);
await app.set({ orientation: 'landscape-left' });
await expect(app.getByTestId('status')).toHaveText(`guide ${landscape}, notified ${landscape}`);
await app.set({ orientation: 'portrait' });

// a suggestion is a button without a name until there are words, but what the app puts above the keys needs one
await focus('accessory', '\\d+');
await expect(key('q')).toBeVisible();
expect(await app.audit()).toEqual([]);
const bar = objc.send(objc.send(objc.send('UIApplication', 'sharedApplication'), 'keyWindow'), 'firstResponder');
objc.send(objc.send(objc.send(objc.send(bar, 'inputAccessoryView'), 'subviews'), 'firstObject'), 'setAccessibilityLabel:', '');
expect((await app.audit()).join('\n')).toMatch(/^app\..* has no name for VoiceOver$/);
return 'no keyboard, the app\'s own input views work, and so does the on-screen keyboard';
