// check: app=MacTest timeout=180 any-runtime macos
// check: covers=src/mac/ax.m,src/mac/menus.m,src/mac/ui.m,src/mac/ticks.m,src/mac/hide.m,src/mac/platform.m,src/script/refs.m,src/script/js/,src/host/skyroomd/inspector/texts.,tests/apps/mactest/
// What a script sees of a macOS app: whole snapshots of its screens (tests/apps/mactest/Screens.swift), its menu bar, and what isn't there.

const probe = (method, ...args) => objc.send('Probe', method, ...args);
const settle = async () => expect(await app.waitForIdle({ timeout: 10000 })).toBe(true);
const open = async (method, ...args) => {
  probe(method, ...args);
  await settle();
};
// Where a window opens depends on the display, and what a ref is on what was there before.
const text = async options => (await app.snapshot(options)).replace(/^( *)e\d+ /gm, '$1').replace(/ at -?[\d.]+,-?[\d.]+\)/g, ' at X,Y)');
const shows = async (what, expected, options) => {
  const seen = await text(options);
  if (seen !== expected.trim()) {
    throw new Error(`${what} is\n${seen}\n\nand not\n${expected}`);
  }
};
const throwsMatching = async (f, re) => {
  let error = 'nothing';
  try {
    await f();
  } catch (e) {
    error = String(e);
  }
  expect(error).toMatch(re);
};

// ---- the first look is soon over, whatever has other refs at each look
probe('tiles:', false);
const start = Date.now();
await app.snapshot();
expect(Date.now() - start).toBeLessThan(6000);
await open('putAway::', 'Tiles', 'close');

const first = `
window "MacTest" (key):
  text "Note: none, framework loaded"
  textbox "Note" value="none"`;
await shows('the first screen', first);

// ---- several windows, a sidebar, a table and a toolbar
await open('openWindow:', 'library');
const library = `
window "Inbox" (key, 760x472 at X,Y):
  toolbar:
    button "Hide Sidebar"
    button "Add" help="New file"
    button "Remove" disabled
    group "Layout" help="How it looks":
      radio "List" selected
      radio "Grid"
    button "More" #ellipsis
    button "Search"
  list "Sidebar":
    heading "Mail"
      row "Inbox, 3" selected
      row "Sent" help="What you wrote"
    heading "Folders"
      row "Work"
        disclosure "Work" value="collapsed"
      row "Home"
        disclosure "Home" value="collapsed"
  table:
    columnheader "Name"
    columnheader "Size"
    columnheader "Star"
    row "Report"
      text "12 KB" #size.Report
      checkbox "Star Report" value="off"
    row "Letter"
      text "3 KB" #size.Letter
      checkbox "Star Letter" value="off"
    row "Photo"
      text "512 KB" #size.Photo
      checkbox "Star Photo" value="off"
window "MacTest" (900x450 at X,Y):
  text "Note: none, framework loaded"
  textbox "Note" value="none"`;
await shows('the library', library);
await expect(app.getByTestId('size.Letter')).toHaveText('3 KB');
expect(await app.getByRole('row').count()).toBe(7);
const letter = app.getByRole('row', { name: 'Letter' }), { ref } = await letter.info();
const { width, height } = app.screen(), box = await letter.boundingBox();
expect(box.x > 0 && box.y > 0 && box.x + box.width <= width && box.y + box.height <= height).toBe(true);

// ---- what is inside a window, a container and a row, and nothing else
const inbox = app.getByRole('window', { name: 'Inbox' }), table = inbox.getByRole('table'), row = name => table.getByRole('row', { name });
expect(await inbox.getByRole('list', { name: 'Sidebar' }).getByRole('row').allTextContents()).toEqual(['Inbox, 3', 'Sent', 'Work', 'Home']);
await expect(inbox.getByRole('textbox')).toHaveCount(0);
await expect(app.getByRole('window', { name: 'MacTest' }).getByRole('textbox')).toHaveCount(1);
for (const own of [inbox.getByRole('window'), row('Letter').getByRole('row'), row('Letter').getByRole('table'), app.getByRole('list').getByRole('list')]) {
  await expect(own).toHaveCount(0);
}
await row('Letter').getByRole('checkbox').check();
await expect(row('Report').getByRole('checkbox')).not.toBeChecked();
await expect(app.getByRole('row').filter({ has: app.getByText('3 KB') })).toHaveText('Letter');
await expect(table.filter({ hasText: '3 KB' })).toHaveCount(1);
await expect(app.getByRole('window').filter({ hasText: 'MacTest' })).toHaveCount(1);   // by its title
await expect(app.getByRole('window').filter({ hasNotText: 'MacTest' })).toHaveCount(1);
await throwsMatching(() => expect(app.getByRole('window', { name: 'Preferences' })).toBeVisible({ timeout: 100 }), /Of that role: e\d+ window "(MacTest|Inbox)".*, e\d+ window "(MacTest|Inbox)"/);
await expect(app.getByRole('row').filter({ has: app.getByTestId('size.Photo') })).toHaveText('Photo');
await expect(table).toContainText('Letter 3 KB Star Letter Photo');
await expect(table).not.toBeDisabled();
await expect(table).not.toBeChecked();
await row('Letter').getByRole('checkbox').uncheck();
await throwsMatching(() => table.getByRole('checkbox', { name: 'Star Lettr' }).tap({ timeout: 100 }), /in e\d+ table. Similar: e\d+ checkbox "Star Letter"/);
await throwsMatching(() => table.getByRole('button', { name: 'Add' }).tap({ timeout: 100 }), /in e\d+ table\. Nothing in it has a similar name/);
await throwsMatching(() => app.getByRole('list', { name: 'Sidebars' }).getByRole('row').tap({ timeout: 100 }), /there is no getByRole\('list', .*Similar: e\d+ list "Sidebar"/);
await throwsMatching(() => table.tap({ timeout: 100 }), /act on one of them/);
expect((await app.ref((await table.info()).ref).info()).role).toBe('table');
await expect(app.getByRole('menu', { name: 'Order' }).getByRole('menu').getByRole('menuitem')).toHaveCount(2);

// ---- controls, and what opens over them
await open('putAway::', 'MacTest', 'close');
await open('openWindow:', 'controls');
await expect(app.ref(ref)).toHaveText('Letter');   // AppKit makes a row anew for each look at it
await open('putAway::', 'Inbox', 'close');
const controls = opened => `
window "Controls" (key):${opened}
  heading "Order"
  textbox "Name" value="Ada" #name focused
  textbox "Note" value="Optional"
  textbox "Password" value="•••"
  checkbox "Gift" value="on"
  switch "Express" value="off"
  combobox "Flavor" value="Plum"
  group "Size":
    radio "S"
    radio "M" selected
  slider "Volume" value="40"
  spinbutton "Count: 2" value="2"
  text "Total, 12 €"
  textbox "Message" value="Two lines"
  disclosure "Details" value="expanded"
  text "Ships on Monday"
  link "Terms"
  image "Favorite" #star.fill
  progressbar "Upload" value="0.25"
  button "Sheet"
  button "Popover"
  button "Alert"
  button "Buy" disabled
  button "Offer 1"
  button "Offer 2"
(3 more off screen: app.snapshot({ all: true }) lists them)`;
await shows('the controls', controls(''));
await expect(app.getByTestId('name')).toHaveValue('Ada');
await expect(app.getByRole('checkbox', { name: 'Gift' })).toBeChecked();
await expect(app.getByRole('button', { name: 'Buy' })).toBeDisabled();
const helpOf = async (role, name) => (await app.getByRole(role, { name }).info()).help;
expect(await helpOf('button', 'Sheet')).toBe('Sheet');   // its name, which the snapshot doesn't repeat
expect(await helpOf('button', 'Buy')).toBe('');
await expect(app.getByText('Ships on Monday')).toBeVisible();
await throwsMatching(() => app.getByRole('button', { name: 'Buzz' }).tap({ timeout: 100 }), /Similar: e\d+ button "Buy"/);
await throwsMatching(() => app.getByRole('listbox').count(), /no role 'listbox'.*combobox/);

const buy = await app.getByRole('button', { name: 'Buy' }).info();
await open('show::', 'sheet', true);
await shows('the sheet', `
window "Controls":
  sheet (key):
    text "Really?"
    button "Done"`);
await throwsMatching(() => app.getByTestId('name').click({ timeout: 100 }), /textbox "Name".* behind an open sheet$/);
await open('show::', 'sheet', false);
expect((await app.ref(buy.ref).info()).name).toBe('Buy');
await open('show::', 'popover', true);
await shows('the popover', controls(`
  popover:
    text "In the popover"
    button "Fine"`));
await open('show::', 'popover', false);
await open('show::', 'alert', true);
await shows('the alert', `
window "Controls":
  dialog (key):
    text "Delete the order?"
    text "It can't be undone."
    button "Cancel" #action-button-2
    button "Delete" #action-button-1`);
await expect(app.getByRole('dialog')).toContainText('Delete the order?');
await expect(app.getByRole('dialog').getByRole('button')).toHaveCount(2);
await expect(app.getByRole('window')).toHaveCount(1);
await throwsMatching(() => app.getByRole('window').getByTestId('name').click({ timeout: 100 }), /textbox "Name".* behind an open dialog$/);
await open('show::', 'alert', false);
await shows('the controls after all that', controls(''));

// ---- while something moves the app isn't idle
probe('show::', 'spinner', true);
await expect(app.getByRole('progressbar')).toHaveCount(2);
expect(await app.waitForIdle({ timeout: 500 })).toBe(false);
await open('show::', 'spinner', false);

// ---- the menu bar is listed only when asked for
const bar = await text({ menuBar: true });
expect(bar).toContain(`
menu "Order":
  menuitem "Send" shortcut=Meta+Shift+S
  menuitem "Take Back" disabled
  menuitem "Urgent" selected
  menu "Sort By":
    menuitem "Name"
    menuitem "Price" shortcut=Alt+ArrowUp
`);
await expect(app.getByRole('menuitem', { name: 'Take Back' })).toBeDisabled();
const send = await app.getByRole('menuitem', { name: 'Send' }).info();
const item = name => app.getByRole('menuitem', { name });
await expect(item('Send').or(item('Urgent'))).toHaveCount(2);
await throwsMatching(() => item('Send').or(app.getByText('Take Back')), /same place: getByRole\('menuitem'.* looks in the menus, getByText\('Take Back'\) in what is in front/);
await throwsMatching(() => app.getByRole('menu').or(app.getByRole('toolbar')), /same place/);
await throwsMatching(() => app.getByRole('window').or(app.getByRole('button')), /looks in every window/);
expect((await app.ref(send.ref).info()).name).toBe('Send');
expect(await app.getByText('Take Back').count()).toBe(0);
await throwsMatching(() => app.getByRole('menuitem', { name: 'Sent' }).tap({ timeout: 100 }), /Similar: e\d+ menuitem "Send"/);
await open('putAway::', 'Controls', 'close');

// ---- values that aren't text, and texts with a common title
await open('openWindow:', 'values');
await shows('the values', `
window "Values" (key):
  spinbutton "People" value="1234567"
  textbox "Due" value="2026-05-04 09:30" focused
  textbox "Far away" value="1970-01-01 14:00"
  textbox "Day" value="2026-05-04"
  button "Tint"
  button "Folder, Show"
  button "Folder, Change"
  text "1, 102 points"
  textbox "Code" value="Required"
  button "Merge"
  button
  group "Save as":
    button "PDF"
    button
  button "Accept"
  button "Bread" value="Rye"
  image "Rating, Favorite" #star.fill
  text "Size, 4 KB"
  text "Size, on disk"
  text "Optional"
  textbox "Comment"
  heading "Address"
  text "Main Street"
  text "Springfield"`);
await expect(app.getByRole('button', { name: 'Bread' })).toHaveValue('Rye');
await open('putAway::', 'Values', 'close');

// ---- the settings
await open('openSettings');
await shows('the settings', `
window "General" (key):
  toolbar:
    tab "General" selected
    tab "Advanced"
  checkbox "Flag" value="off"`);
await open('putAway::', 'General', 'close');

// ---- what is wrong in SwiftUI and AppKit, and nothing in what only looks so
await open('audit');
const faint = name => `app.getByRole('text', { name: '${name}' }) has a text with the contrast 1.5, `;
const mistakes = await app.audit();
expect(mistakes.map(line => line.replace(/#\w+ on .*/, ''))).toEqual([
  faint('Faint label'),
  'app.getByRole(\'button\', { name: \'Send a reminder\' }) has a title that doesn\'t fit, it is cut with "…"',
  "app.getByRole('button').nth(1) has no name for VoiceOver",
  "app.getByRole('button').nth(2) has no name for VoiceOver",
  faint('Paid yesterday'),
  'app.getByRole(\'button\', { name: \'Archive all of them\' }) has a title that doesn\'t fit, it is cut with "…"',
]);
await open('putAway::', 'Audit', 'close');

// ---- AppKit alone
await open('appKit');
await shows('AppKit', `
window "AppKit" (key):
  textbox "Name:" value="Ada" #appkit.name focused
  text "Color:"
  combobox value="Red" #appkit.color
  searchbox "Search"
  combobox value="One"
  radio "Day"
  radio "Week" selected
  slider "Warmth" value="0.3"
  checkbox "Loud" value="mixed" help="Hard to miss"
  radio "Left" selected
  button "Go" disabled
  button "Dot"
  button "Dot"
  tab "First" selected
  tab "Second"
  text "In First"
  list:
    row "Fruit"
      disclosure "Fruit" value="expanded"
      row "Apple" selected
      row "Pear"
    row "Bread"
      disclosure "Bread" value="collapsed"`);
expect(await helpOf('checkbox', 'Loud')).toBe('Hard to miss');
expect(await helpOf('slider', 'Warmth')).toBe('Warmth');   // it has no other name
const places = async () => {
  const dots = await Promise.all((await app.getByRole('button', { name: 'Dot' }).all()).map(dot => dot.info()));
  return JSON.stringify(dots.map(({ ref, frame }) => [ref, frame.x]).sort());
};
const before = await places();
probe('swapDots');
expect(await places()).toBe(before);
await open('expandAll');
expect(await text()).toMatch(/^  list \(\d+ of 54 rows\):\n    row "Fruit"/m);
expect(await app.getByText('Roll 50').count()).toBe(0);
await expect(app.getByRole('row').filter({ hasText: 'Apple' })).toHaveText('Apple');   // and not the row that it is in
await app.getByRole('list').scrollToEnd();
await expect(app.getByText('Roll 50')).toBeVisible();
await expect(app.getByText('In First').getByRole('row')).toHaveCount(0);   // though the first row in sight is indented
await app.getByRole('list').scrollToEnd({ edge: 'top' });
probe('openMenu:', true);
await expect(app.getByRole('menuitem')).toHaveCount(2);
expect(await text()).toMatch(/^menu:\n  menuitem "Red" selected.*\n  menuitem "Green"$/);
await throwsMatching(() => app.getByTestId('appkit.name').click({ timeout: 100 }), /behind an open menu/);
probe('openMenu:', false);
await expect(app.getByRole('searchbox')).toBeVisible();

// ---- windows that are put away. The Dock would minimize one, and the app can't reach it (docs/macos.md)
await open('putAway::', 'AppKit', 'minimize');
expect(await text()).toContain('window "AppKit" (key):');
await open('putAway::', '', 'hide');
await shows('the hidden app', '(the app is hidden)');
await open('putAway::', '', 'unhide');
expect(await text()).toContain('window "AppKit" (key):');
await open('putAway::', 'AppKit', 'close');
await shows('the app without a window', '(no window is open)');
await throwsMatching(() => app.getByText('Nowhere').tap({ timeout: 100 }), /There is: \(no window is open\)$/);
expect(app.screen().width).toBe(0);
await throwsMatching(() => expect(app.getByText('Note')).toBeVisible({ timeout: 100 }), /no element/);
await open('openWindow:', 'glass');
await shows('a window with one text', `
window "Glass" (key):
  text "Glass"`);

// ---- a ref stays with its row, whatever the row says, also when the list is filtered or scrolled
await open('openWindow:', 'rows');
const refOf = async locator => (await locator.info()).ref, jar = n => app.getByRole('row', { name: `Jar ${n}` });
const refsOf = async row => [await refOf(row), await refOf(row.getByRole('button', { name: 'Use' })), await refOf(row.getByRole('button', { name: 'Add' }))];
const allOf = async locator => Promise.all((await locator.all()).map(refOf));
const areGone = async refs => {
  for (const ref of refs) {
    await throwsMatching(() => app.ref(ref).tap({ timeout: 100 }), /is gone/);
  }
};
const filter = app.getByRole('textbox', { name: 'Filter' }), only = async n => {
  await filter.fill(`${n}`);
  await expect(app.getByRole('row')).toHaveCount(1);
};
const in10 = await refsOf(jar(10)), [jar12, use12, add12] = await refsOf(jar(12));
await only(12);
await areGone(in10);
await app.ref(use12).tap();
await expect(app.ref(jar12)).toHaveText('Jar 12: 1');
await app.ref(add12).tap();
await app.ref(add12).tap();
await expect(app.ref(jar12)).toHaveText('Jar 12: 3');
for (const n of [13, 15]) {   // alike, and without a text
  await filter.fill('');
  const one = await refsOf(app.getByRole('row').nth(n - 10)), other = await refsOf(app.getByRole('row').nth(n - 9));
  await only(n + 1);
  await areGone(one);
  for (const ref of other) {
    await app.ref(ref).tap();
  }
}
await filter.fill('');
const parts = app.getByRole('heading', { name: 'Part' }), part = await refOf(parts.first()), nextPart = await refOf(parts.last());
await filter.fill('19');
await expect(parts).toHaveCount(1);
await areGone([part]);
await app.ref(nextPart).tap();
await filter.fill('');
const far = [await refOf(app.getByRole('row', { name: 'Far' })), ...await allOf(app.getByRole('button', { name: 'Use' }))];
await app.scrollTo(jar(59));   // another row like it comes
await expect(app.getByRole('row', { name: 'Far' })).toHaveCount(1);
await areGone(far);
await open('putAway::', 'Rows', 'close');

// AppKit's own: items that all have the same hash, and a table that only has numbers of rows and uses their views again
await open('boxes:', ['Tin', 'Can']);
const [tins, cans, cells] = [0, 1, 2].map(i => app.getByRole('list').nth(i).getByRole('row'));
const inTable = await refOf(tins.first().getByRole('button')), can = await refOf(cans.last()), inOutline = await refOf(cans.last().getByRole('button'));
const drawn = await allOf(cells);
for (const ref of [inTable, inOutline]) {
  await app.ref(ref).tap();
  await app.ref(ref).tap();
}
expect(await Promise.all([tins, cans].map(rows => rows.allTextContents()))).toEqual([['Tin: 0', 'Can: 2'], ['Tin: 2', 'Can: 0']]);
await expect(app.ref(can)).toHaveText('Can: 0');
await open('boxes:', ['Jug', 'Can']);
await areGone([can, inOutline, inTable, drawn[0]]);
expect(await refOf(cells.last())).toBe(drawn[1]);
await open('boxes:', Array.from({ length: 60 }, () => 'Box'));
const boxes = await allOf(tins);
await app.getByRole('list').first().scrollToEnd();
await areGone(boxes);
await open('putAway::', 'Boxes', 'close');

// two lists with the same items
await open('openWindow:', 'pair');
const adds = app.getByRole('button', { name: 'Add' }), pair = [await allOf(app.getByRole('row')), await allOf(adds)];
await app.getByRole('button', { name: 'Shorten' }).tap();
await expect(adds).toHaveCount(5);
await areGone(pair.map(refs => refs[0]));
for (const ref of pair[1].slice(1)) {
  await app.ref(ref).tap();
}
await expect(app.getByTestId('used')).toHaveText('left 2 left 3 right 1 right 2 right 3');
await open('putAway::', 'Pair', 'close');

// lists without rows: a collection view, which uses its items again, and a browser, whose elements are others at each look
const tileRefs = async () => (await Promise.all(['Use', 'Plus', 'Listed'].map(name => allOf(app.getByRole('button', { name }))))).map(refs => refs.slice(0, 2));
await open('tiles:', false);
expect(await app.snapshot()).toMatch(/\n\(it scrolls on below, past what is listed: app\.scrollTo\(locator\) gets there\)$/);
const tiles = await tileRefs();
await app.ref(tiles[0][1]).tap();
await app.ref(tiles[1][0]).tap();
await app.ref(tiles[2][1]).tap();
await open('openWindow:', 'input');
const texts = await Promise.all((await app.getByRole('textbox').all()).map(one => one.info()));
await app.getByRole('textbox').nth(texts.findIndex(({ value }) => value === 'File 1')).tap();   // is another one once its window is in front
await app.getByRole('window', { name: 'Tiles' }).getByRole('list').first().scrollToEnd();
await areGone(tiles.flat());
await app.getByRole('button', { name: 'Use' }).last().tap();
expect(objc.send('Probe', 'tilesUsed')).toBe(' 1 0 1 file 1 59');
await open('putAway::', 'Input', 'close');
await open('putAway::', 'Tiles', 'close');
await open('tiles:', true);
const aside = await tileRefs();
await open('scrollTiles:', 5000);
await areGone(aside.flat());
await open('putAway::', 'Tiles', 'close');

// ---- the ref of an element that is gone waits for its like in the same window
await open('openWindow:', 'input');
const twin = async (shown, title) => {
  probe('twin:in:', shown, title);
  await app.snapshot();
};
const twins = () => app.getByRole('button', { name: 'Twin' });
await twin(true, 'Glass');
const { ref: mine } = await twins().info();
await twin(false, 'Glass');
await twin(true, 'Input');
expect((await twins().info()).ref).not.toBe(mine);
await twin(true, 'Glass');
expect((await twins().last().info()).ref).toBe(mine);
await twin(false, 'Glass');
await twin(false, 'Input');
await app.getByRole('menuitem', { name: 'Ask' }).tap();
await twin(true, '');   // the alert, which blocks the other windows
expect((await twins().info()).ref).not.toBe(mine);
await app.getByRole('button', { name: 'No' }).tap();
await twin(true, 'Glass');
expect((await twins().info()).ref).toBe(mine);
