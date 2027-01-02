// check: app=MacTest timeout=240 any-runtime macos
// check: covers=src/mac/input.m,src/mac/hide.m,src/mac/ax.m,src/mac/menus.m,src/mac/leave.m,src/mac/focus.m,src/mac/platform.m,src/script/js/,tests/apps/mactest/
// What a script does in a macOS app, by what the app says came of it (tests/apps/mactest/Input.swift), and how an action fails that can't be done.

const probe = (method, ...args) => objc.send('Probe', method, ...args);
const open = async (method, ...args) => {
  probe(method, ...args);
  await app.waitForIdle();
};
const get = (role, name, options) => app.getByRole(role, { name, ...options });
const did = app.getByTestId('did');
const fails = async (f, re) => {
  let error = 'nothing';
  try {
    await f();
  } catch (e) {
    error = String(e);
  }
  expect(error).toMatch(re);
};
const soon = { timeout: 300 };

await open('openWindow:', 'input');

// ---- the mouse
const canvas = get('image', 'Canvas'), report = app.getByText('Report', { exact: true });
for (const [options, what] of [[undefined, 'click'], [{ button: 'right' }, 'right click'], [{ clickCount: 2 }, 'click 2'], [{ modifiers: ['Shift', 'Meta'] }, 'shift command click']]) {
  await canvas.click(options);
  await expect(did).toHaveText(what);
}
await report.dblclick();
await expect(did).toHaveText('opened');
await get('row', 'Line 1').click();
await get('row', 'Line 3').dblclick();   // the click before is no part of it
await expect(did).toHaveText('opened line 3');
for (const there of [true, false]) {
  await get('row', 'Line 1').click();
  const moves = sleep(200).then(() => probe('news:', there));
  await get('row', 'Line 4').click({ clickCount: 2 });
  await moves;
  await expect(did).toHaveText('opened line 4');
  await get('row', 'Line 3').dblclick();
  await expect(did).toHaveText('opened line 3');
}
await fails(() => canvas.click({ button: 'middle' }), /button is "left" or "right"/);
await fails(() => canvas.click({ clickCount: 0 }), /clickCount/);
await fails(() => canvas.click({ modifiers: ['Hyper'] }), /modifiers/);
await expect(did).toHaveText('opened line 3');
await fails(() => app.tap(5000, 10), /no window at \(5000, 10\)/);

// ---- the pointer: what is under it, a tooltip, the wheel, and drags
await canvas.hover();
await expect(did).toHaveText('entered');
await get('button', 'Press').hover();
await expect(did).toHaveText('left');
await report.hover();
await expect(did).toHaveText('over the report');
await get('link', 'Terms').hover();
await expect(did).toHaveText('off the report');
await expect(get('tooltip', 'What you agree to')).toBeVisible();
await expect(app.getByText('What you agree to')).toHaveCount(0);
await canvas.hover();
await expect(app.getByRole('tooltip')).toHaveCount(0);
await app.mouse.wheel(5, 30);
await expect(did).toHaveText('scrolled by -5, -30');
await canvas.click();
await expect(did).toHaveText('click');
await app.mouse.move(-500, -500);
await expect(did).toHaveText('left');
await canvas.click({ button: 'right' });
await report.click();   // takes the pointer along
await expect(did).toHaveText('left');
await canvas.hover({ position: { x: 5, y: 5 } });
await expect(did).toHaveText('entered');
await app.mouse.move(-500, -500);
await fails(() => app.mouse.wheel(0, 30), /the pointer is over no window/);
await get('button', 'Press').hover();
await fails(() => app.mouse.wheel(0, 30), /nothing in the app scrolls there/);
await get('menuitem', 'By Name').tap();   // the error was of the wheel alone
await get('row', 'Line 2').hover();
await app.mouse.wheel(0, 300);
await expect(app.getByText('Line 2', { exact: true })).toHaveCount(0);
await app.mouse.wheel(0, -300);
await expect(app.getByText('Line 2', { exact: true })).toBeVisible();
for (const f of [() => app.mouse.wheel(30), () => app.mouse.move(), () => app.swipe(1, 2, 3)]) {
  await fails(f, /TypeError: .* takes/);
}
await fails(() => get('window', 'Input').hover(), /has no place for the pointer/);
await fails(() => get('menuitem', 'By Name').hover(), /has no place for the pointer/);
await fails(() => get('menuitem', 'By Name').dragTo(canvas), /has no place for the pointer/);
await fails(() => canvas.dragTo(get('menuitem', 'By Name')), /has no place on the screen/);
await fails(() => canvas.hover({ position: { x: 5 } }), /is outside of/);
await fails(() => canvas.hover({ modifiers: ['Shift'] }), /TypeError: hover takes/);
await fails(() => canvas.hover({ position: { x: 5, y: -10 } }), /is outside of what is seen of .*Canvas/);
await report.click({ button: 'right' });
for (const f of [() => app.mouse.wheel(0, 30), () => app.mouse.move(20, 20), () => app.swipe(20, 20, 30, 30)]) {
  await fails(f, /a menu is open/);
}
await app.press('Escape');

const at = await canvas.boundingBox();
await app.swipe(at.x + 20, at.y + 20, at.x + 120, at.y + 30);
await expect(did).toHaveText('drag by 100, 10');
await app.swipe(at.x + 20, at.y + 20, at.x + 120, at.y + 30, at.x + 30, at.y + 25);
await expect(did).toHaveText('drag by 10, 5');
await canvas.dragTo(canvas, { sourcePosition: { x: 10, y: 10 }, targetPosition: { x: 40, y: 5 } });
await expect(did).toHaveText('drag by 30, -5');
await fails(() => canvas.dragTo(report, { sourcePosition: { x: 5, y: -10 } }), /is outside of what is seen of .*Canvas/);
await fails(() => app.getByText('Line 1').dragTo(app.getByText('Line 3')), /drag: nothing there takes what is dropped/);
await fails(() => did.dragTo(report), /nothing in the app takes it/);
await fails(() => canvas.swipe('left'), /a mouse has none.*wheel/);
const placed = () => objc.send(objc.send(objc.send('NSApplication', 'sharedApplication'), 'keyWindow'), 'frame');
const before = placed(), { frame: { x, y } } = await get('window', 'Input').info();
await app.swipe(x + 300, y + 10, x + 340, y + 50);   // by its title bar
expect(placed()).toEqual({ ...before, x: before.x + 40, y: before.y - 40 });

// ---- keys, whatever the layout of the user's keyboard
for (const [key, what] of [['Meta+1', 'key 1'], ['Meta+2', 'key 2'], ['Meta+Shift+2', 'shifted'], ['Meta+[', 'key ['], ['Meta+/', 'key /'], ['Meta+Shift+/', 'help'], ['Meta+=', 'key ='],
                           ['Meta+Shift+=', 'larger'], ['Meta+`', 'key `'], ['Meta+z', 'key z'], ['Meta+Shift+3', 'pressed']]) {
  await app.press(key);
  await expect(did).toHaveText(what);
}
await fails(() => app.press('Meta+k'), /nothing in the app takes Meta\+K/);
await fails(() => app.press('Meta+9'), /Meta\+9 is of the menu item "Never", which is disabled/);
await app.press('Escape');   // only a warning

// ---- text
const text = get('textbox', 'Text');
await fails(() => app.type('a'), /no text input has keyboard focus/);
await text.fill('Žluťoučký kůň');
await expect(text).toHaveValue('Žluťoučký kůň');
await text.fill('ab');
await text.type('c');
for (const key of ['Shift+2', '1', ';', 'ArrowLeft', 'Backspace']) {
  await text.press(key);
}
await expect(text).toHaveValue('abc@;');
await fails(() => app.press('Meta+k'), /nothing in the app takes Meta\+K/);   // nor does the field
await fails(() => app.press('Meta+9'), /"Never", which is disabled/);
await app.press('ArrowRight');
await app.press('Meta+a');
await app.press('Meta+c');
await app.press('ArrowRight');
await app.press('Meta+v');
await expect(text).toHaveValue('abc@;abc@;');

// ---- a date, of which the field shows only a part
const when = get('textbox', 'When');
await when.fill('2027-01-02 13:45');
await expect(when).toHaveValue('2027-01-02 13:45');
await fails(() => when.fill('tomorrow'), /can't be "tomorrow"\. It takes a date as yyyy-MM-dd HH:mm/);

// ---- menus: of the menu bar, without opening it, of a button and of a right click
await get('menuitem', 'By Name').tap();
await expect(did).toHaveText('sorted by name');
await fails(() => get('menuitem', 'Never').tap(soon), /menuitem "Never".* is disabled, and of the menu bar: no other menu is open/);
await get('button', 'Export').tap();
await fails(() => get('button', 'Press').tap(), /behind an open menu\. app\.press\("Escape"\)/);
await get('menuitem', 'PNG').tap();
await expect(did).toHaveText('exported a PNG');
await report.click({ button: 'right' });
await expect(get('heading', 'This File')).toBeVisible();
await fails(() => get('menuitem', 'Lock').tap(soon), /menuitem "Lock".* is disabled$/m);
await fails(() => get('menuitem', 'Archive').click({ button: 'right' }), /takes no button/);
expect(objc.send('Probe', 'userSwitchesApps')).toBe(true);   // the app hears of it, but its menu stays open
await app.waitForIdle();
await get('menuitem', 'Archive').tap();
await expect(did).toHaveText('archived');
await report.click({ button: 'right' });
await app.press('ArrowDown');
await app.press('Enter');
await expect(did).toHaveText('renamed');
await report.click({ button: 'right' });
await fails(() => app.press('Enter'), /no item of the open menu is highlighted/);
await report.click({ button: 'right' });
await app.press('Escape');
await expect(app.getByText('Archive')).toHaveCount(0);

// ---- an alert that holds up the main queue, and one that holds up the main thread for a while
await get('menuitem', 'Ask').tap();
await fails(() => canvas.tap(soon), /behind an open dialog/);
await fails(() => get('window', 'Input').tap(soon), /stays behind an open menu or dialog/);
await get('button', 'No').tap();
await expect(did).toHaveText('no');
await get('menuitem', 'Pause').tap();
await expect(did).toHaveText('paused');
for (let blocks = 0; blocks < 10; blocks++) {   // one that opens while the script looks for input that the app has yet to take
  objc.send('Probe', 'askAfter:', blocks);
  await app.waitForIdle();
  await get('button', 'OK').tap();
  await expect(did).toHaveText(`answer ${blocks + 1}`);
}

// ---- what would leave the app
await text.tap();   // or AutoFill is disabled
await get('link', 'Terms').tap();
expect(app.openedURLs('**/terms')).toEqual([{ url: 'https://example.com/terms', opened: false }]);
for (const [name, what] of [['Hide Others', 'hiding other apps'], ['Emoji & Symbols', 'the Character Viewer'], ['Minimize', 'minimizing a window'],
                            ['Passwords…', 'AutoFill'], ['Show in Finder', 'Finder to show /bin/ls']]) {
  await fails(() => get('menuitem', name).tap(), new RegExp(`nothing came of it: the app asked for ${what}`));
}
await expect(did).toHaveText('went on');

// ---- file panels that nobody answers (mac-panels.sh has those that somebody does)
await get('button', 'Save').tap();
await fails(() => text.fill('behind it', soon), /behind an open dialog/);
await get('checkbox', 'Draft').check();
await get('button', 'Cancel').tap();
await expect(did).toHaveText('saved 0');
await get('button', 'Open').tap();
await expect(app.getByText('Which notes?')).toBeVisible();
await fails(() => get('button', 'Open').tap(), /no files can be chosen: a panel is already open/);
await expect(did).toHaveText('opened 0');
await app.getByText('Which notes?').click();
await app.press('Escape');
await expect(app.getByText('Which notes?')).toHaveCount(0);
await text.fill('it works again');

// ---- a list, of which a part exists
await fails(() => app.getByText('Line 60').tap(soon), /app\.scrollTo\(locator\) finds a row/);
await fails(() => app.scrollTo(app.getByText('Line 90')), /isn't on the way to the end of what scrolls in the key window/);
const there = app.scrollTo(app.getByText('Line 60'));
await sleep(50);
probe('lateRows');   // to the left of it, from where x and y count
await there;
await expect(app.getByText('Line 60')).toBeVisible();
await get('window', 'Late').close();
await app.scrollTo(app.getByText('Line 2', { exact: true }));
probe('lateRows');   // none is passed, on the way down or up
await app.scrollTo(app.getByText('Late 21'));
await app.scrollTo(app.getByText('Late 13'));
await get('window', 'Late').close();

// ---- what takes no click, key, date or file although it looks as if it did
await open('openWindow:', 'covered');
const covered = get('window', 'Covered'), below = get('button', 'Below'), cover = get('checkbox', 'Cover'), what = app.getByTestId('covered.did');
await get('window', 'Input').getByRole('link').hover();
await expect(app.getByRole('tooltip')).toHaveCount(1);
await below.hover();
await expect(app.getByRole('tooltip')).toHaveCount(0);
await cover.check();
await fails(() => below.tap(), /nothing in the app takes the click on e\d+ button "Below"/);
await fails(() => below.click({ button: 'right' }), /nothing in the app takes the click/);
await fails(() => get('checkbox', 'Checked').tap(), /nothing in the app takes the click/);
await fails(() => get('row', 'Low 1').tap(soon), /covered by what is drawn over it/);
await cover.uncheck();
await below.tap();
await expect(what).toHaveText('below');
await get('checkbox', 'Checked').check();
await get('checkbox', 'cM').uncheck();
await get('button', 'In a form').tap();
await expect(what).toHaveText('in the form');
await fails(() => get('button', 'Dimmed').tap(), /nothing in the app takes the click/);   // where AppKit has gesture recognizers of its own
for (const size of ['On', 'M', 'All']) {
  await get('radio', size).tap();
  await expect(get('radio', size)).toBeChecked();
}
await app.getByText('Watched').tap();
await expect(what).toHaveText('recognized');
await app.getByText('In a card').tap();
await expect(what).toHaveText('card');
await get('row', 'Low 1').tap();
await app.getByText('Idle').tap();   // only a warning
await app.getByText('Selectable').tap();
for (const key of ['Meta+k', 'Meta+9', 'F5', 'a', 'Enter']) {
  await fails(() => app.press(key), /nothing in the app takes|which is disabled/);
}
await get('textbox', '').first().tap();   // only to read
await app.press('Meta+a');
for (const key of ['Meta+k', 'F5', 'a', 'Space', 'Enter']) {
  await fails(() => app.press(key), /nothing in the app takes/);
}
await fails(() => get('textbox', 'Due').fill('2020-01-01'), /can't be "2020-01-01"\. It takes no such date\. The nearest it takes: 2026-06-01/);
await expect(get('textbox', 'Due')).toHaveValue('2026-07-01');
await get('textbox', 'Due').fill('2026-12-31');
await expect(get('textbox', 'Due')).toHaveValue('2026-12-31');
for (let i = 0; i < 2; i++) {
  await get('button', 'Kept').tap();
  await get('button', 'Cancel').tap();
  await expect(what).toHaveText('kept 0');
  await get('button', 'Import').tap();
  await get('button', 'Cancel').tap();
  await expect(what).toHaveText('imported nothing');
}
await open('put:over:', 'Input', 'Covered');
await app.getByText('Low 2', { exact: true }).scrollToEnd();   // of the window behind
await expect(app.getByText('Low 79')).toBeVisible();
await expect(app.getByText('Line 2', { exact: true })).toBeVisible();
await covered.close();

// ---- windows: one over another goes behind it, also when the locator would then find another
const over = get('window', 'Cover');
await open('cover:', 'Input');
await canvas.tap();
await expect(did).toHaveText('click');
await over.tap();
objc.send(objc.send(objc.send('NSApplication', 'sharedApplication'), 'keyWindow'), 'orderFrontRegardless');   // also over the window of the app the user is in
await canvas.click({ clickCount: 2 });
await expect(did).toHaveText('click 2');
await over.tap();
expect((await app.snapshot()).startsWith('window "Cover" (key')).toBe(false);   // empty, so it is an element
expect((await app.ax.elements())[0].name).toBe('Cover');
objc.send('Probe', 'pop:', 'Cover');
await expect(app.getByText('Popped')).toBeVisible();
await expect(over).toHaveCount(1);
await app.press('Escape');
await expect(app.getByText('Popped')).toHaveCount(0);
const windows = await app.getByRole('window').count(), front = objc.send(objc.send('NSApplication', 'sharedApplication'), 'keyWindow');
const blank = objc.send(objc.send('NSWindow', 'alloc'), 'init');
objc.send(front, 'beginSheet:completionHandler:', blank, null);
await expect(app.getByRole('sheet')).toHaveCount(1);
await expect(app.getByRole('window')).toHaveCount(windows);
objc.send(front, 'endSheet:', blank);
await expect(app.getByRole('sheet')).toHaveCount(0);
await app.getByRole('textbox').nth(0).fill('first');
await expect(text).toHaveValue('first');
await fails(() => over.resize({ width: 300, height: 200 }), /has a fixed size/);
await over.close();
await expect(over).toHaveCount(0);
await fails(() => text.close(), /is no window/);
const input = get('window', 'Input'), { frame } = await input.info();
await input.resize({ width: frame.width + 40, height: frame.height + 30 });
const larger = (await input.info()).frame;
expect([larger.width, larger.height]).toEqual([frame.width + 40, frame.height + 30]);
await fails(() => input.resize({ width: 20, height: 20 }), /the app has .* be \d+x\d+, not 20x20/);
await fails(() => input.resize({}), /takes \{ width, height \}/);
const { ref } = await canvas.info();
await app.press('Meta+w');
await expect(input).toHaveCount(0);
await fails(() => app.ref(ref).tap(soon), /is gone/);
