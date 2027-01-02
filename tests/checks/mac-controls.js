// check: app=MacTest timeout=240 any-runtime macos
// check: covers=src/mac/input.m,src/mac/ax.m,src/mac/menus.m,src/mac/hide.m,src/script/js/,tests/apps/mactest/
// What a script does with the controls of a macOS app: settings, a sidebar, a table, sheets, popovers and what only AppKit has (tests/apps/mactest/Screens.swift).

const probe = (method, ...args) => objc.send('Probe', method, ...args);
const open = async (method, ...args) => {
  probe(method, ...args);
  await app.waitForIdle();
};
const get = (role, name, options) => app.getByRole(role, { name, ...options });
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

// ---- the controls
await open('openWindow:', 'controls');
await get('textbox', 'Message').fill('don\'t "b" -- c');
await sleep(1500);   // after which AppKit would have put in its quotes
await expect(get('textbox', 'Message')).toHaveValue('don\'t "b" -- c');
const box = name => get('checkbox', name), flavor = get('combobox', 'Flavor');
await box('Gift').uncheck();
await expect(box('Gift')).not.toBeChecked();
await get('switch', 'Express').check();
await flavor.tap();
await get('menuitem', 'Fig').tap();
await expect(flavor).toHaveValue('Fig');
await fails(() => flavor.fill('Plum'), /not a text field\. Tap it, then its menuitem/);
await fails(() => flavor.dblclick(), /after the first click another window is at/);
await app.press('Escape');
await get('radio', 'S').tap();
await expect(get('radio', 'S')).toBeChecked();
const volume = get('slider', 'Volume'), track = await volume.boundingBox();
await volume.fill('0');
await volume.dragTo(volume, { sourcePosition: { x: 8, y: track.height / 2 }, targetPosition: { x: track.width / 2, y: track.height / 2 } });
expect(Number(await volume.value())).toBeGreaterThan(40);
await volume.fill('75');
await expect(get('slider', 'Volume')).toHaveValue('75');
await get('spinbutton', /Count/).fill('5');
await expect(get('spinbutton', /Count/)).toHaveValue('5');
await fails(() => get('spinbutton', /Count/).tap(), /count up and down: fill/);
await fails(() => get('button', 'Buy').tap(soon), /button "Buy" disabled is disabled/);
await get('textbox', 'Password').fill('longer');
await expect(get('textbox', 'Password')).toHaveValue('••••••');
await get('textbox', 'Message').fill('One\nTwo\nThree');
await expect(get('textbox', 'Message')).toHaveValue('One\nTwo\nThree');
await app.waitForIdle();
const undo = objc.send(objc.send(objc.send('NSApplication', 'sharedApplication'), 'keyWindow'), 'undoManager');
expect([objc.send(undo, 'canUndo'), objc.send(undo, 'groupingLevel')]).toEqual([true, 0]);   // else a document isn't edited yet, and saving it hangs
await get('disclosure', 'Details').tap();
await expect(app.getByText('Ships on Monday')).toHaveCount(0);
await get('button', 'Offer 5').tap();   // scrolled to first
await get('button', 'Popover').tap();
await get('button', 'Fine').tap();
await expect(get('button', 'Fine')).toHaveCount(0);
await get('button', 'Sheet').tap();
await fails(() => get('button', 'Alert').tap(soon), /behind an open sheet$/);
await fails(() => get('window', 'Controls').close(soon), /keeps .* open/);
await app.press('Enter');
await expect(app.getByText('Really?')).toHaveCount(0);
await get('button', 'Alert').tap();
await get('button', 'Cancel').tap();
await expect(get('button', 'Cancel')).toHaveCount(0);

// ---- the settings and their tabs
await app.press('Meta+,');
await get('tab', 'Advanced').tap();
await expect(app.getByText('Nothing here')).toBeVisible();
await get('window', 'Advanced').close();

// ---- a sidebar, a table, a toolbar
await open('openWindow:', 'library');
const sidebar = async () => (await get('row', 'Sent').info()).frame, column = async () => (await get('columnheader', 'Name').info()).frame;
const mailbox = await sidebar();
await app.swipe(mailbox.x + mailbox.width - 2, mailbox.y + 100, mailbox.x + mailbox.width + 38, mailbox.y + 100);
expect((await sidebar()).width).toBeGreaterThan(mailbox.width + 30);
const header = await column(), edge = header.x + header.width;
await app.swipe(edge, header.y + 10, edge + 40, header.y + 10);
expect((await column()).width).toBeGreaterThan(header.width + 30);
await get('row', 'Sent').tap();
await expect(get('row', 'Sent')).toBeSelected();
await get('disclosure', 'Work').tap();
await expect(get('row', 'Plans')).toBeVisible();
await box('Star Letter').tap();
await expect(box('Star Letter')).toBeChecked();
await get('radio', 'Grid').tap();
await expect(get('radio', 'Grid')).toBeChecked();
await get('button', 'More').tap();
await get('menuitem', 'Archive').tap();
await get('button', 'Hide Sidebar').tap();
await expect(get('row', 'Sent')).toHaveCount(0);

// ---- AppKit's own
await open('appKit');
await app.getByTestId('appkit.color').tap();
await get('menuitem', 'Green').tap();
await expect(app.getByTestId('appkit.color')).toHaveValue('Green');
await get('combobox', '').nth(1).fill('Two');
await expect(get('combobox', '').nth(1)).toHaveValue('Two');
await app.getByRole('slider').first().fill('0.8');
await get('tab', 'Second').tap();
await expect(app.getByText('In Second')).toBeVisible();
await get('disclosure', 'Bread').tap();
await app.scrollTo(get('row', 'Roll 50'));
await get('row', 'Roll 50').tap();
await expect(get('row', 'Roll 50')).toBeSelected();

// ---- tabs that the app shows itself, in a view that AppKit still takes for its own tabs
const { send } = objc, tabs = send(send('NSTabView', 'alloc'), 'init'), segments = send(send('NSSegmentedControl', 'alloc'), 'init');
send(tabs, 'setTabViewType:', 6);
send(tabs, 'setFrame:', { x: 20, y: 20, width: 260, height: 120 });
send(segments, 'setSegmentCount:', 2);
for (const [i, name] of ['Info', 'Outline'].entries()) {
  const item = send(send('NSTabViewItem', 'alloc'), 'initWithIdentifier:', name);
  send(item, 'setLabel:', name);
  send(tabs, 'addTabViewItem:', item);
  send(segments, 'setLabel:forSegment:', name, i);
}
const areTabs = send(segments, 'respondsToSelector:', 'setRole:');   // from macOS 27
if (areTabs) {
  send(segments, 'setRole:', 1);
}
send(segments, 'setFrame:', { x: 0, y: 0, width: 200, height: 30 });
send(tabs, 'addSubview:', segments);
await open('window:', { title: 'Tabs' });
send(send(send(send('NSApplication', 'sharedApplication'), 'keyWindow'), 'contentView'), 'addSubview:', tabs);
const outline = get(areTabs ? 'tab' : 'radio', 'Outline');
await outline.tap();
await (areTabs ? expect(outline).toBeSelected() : expect(outline).toBeChecked());

await app.press('Meta+Alt+w');
await expect(app.getByRole('window')).toHaveCount(0);
