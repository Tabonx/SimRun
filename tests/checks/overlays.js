// check: app=Overlays timeout=300 parts=sheets,menus,pages,rows,moves
// check: covers=src/script/,src/sim/shims/app/script/,src/sim/shims/app/accessibility/,src/sim/shims/app/drag/,src/sim/shims/app/scenes/
// overlays.js — snapshots and taps with something on top of the page, in the Overlays app; exits 1 at the first step
// that fails. What it expects is what XCUITest sees in the Simulator (tests/reference). Freshly launched:
//
//   skyroom run build/apps/Overlays.app &
//   skyroom eval Overlays -f tests/checks/overlays.js   (or: make check CHECK=overlays)

const only = typeof PART === 'undefined' ? '' : PART;
let part = 'sheets';
// Each step starts and ends on the first page.
const step = async (name, f) => {
  if (only && only !== part) {
    return;
  }
  const t = Date.now();
  await f();
  console.log(`ok  ${name} (${Date.now() - t} ms)`);
};
const button = name => app.getByRole('button', { name, exact: true });
const status = text => expect(app.getByTestId('status')).toHaveText(text);
const within = (name, around, id) => new RegExp(`button "${name}" #circle is within e\\d+ button "${around}" #${id}\\. ` +
  `Name both: app\\.getByTestId\\('${id}'\\)\\.getByTestId\\('circle'\\)$`);
// The screen has to be these elements and nothing else.
const screen = async (...expected) => {
  const seen = (await app.ax.elements()).map(e => `${e.role} ${e.name}`);
  if (JSON.stringify(seen) !== JSON.stringify(expected)) {
    throw new Error(`expected ${JSON.stringify(expected)}\nreceived ${JSON.stringify(seen)}`);
  }
};

await step('alert: only the alert is there', async () => {
  await button('Alert').tap();
  await screen('text Remove it?', "text This can't be undone.", 'button Cancel', 'button Remove');
  const alert = app.getByRole('dialog', { name: 'Remove it?' });
  expect(await alert.getByRole('button').allTextContents()).toEqual(['Cancel', 'Remove']);
  await expect(alert).toContainText("can't be undone");
  await button('Cancel').tap();
  await status('alert: cancel');
});

await step('confirmation dialog', async () => {
  await button('Dialog').tap();
  await screen('text Sort by', 'button Name', 'button Date');
  await button('Date').tap();
  await status('dialog: date');
});

for (const style of ['UIKit alert', 'UIKit action sheet']) {
  await step(style, async () => {
    await button(style).tap();
    await screen('text UIKit title', 'text UIKit message', 'button Cancel', 'button Go');
    await button('Go').tap();
    await status('uikit: go');
  });
}

for (const detent of ['Large', 'Medium']) {
  await step(`${detent.toLowerCase()} sheet`, async () => {
    await button(`${detent} sheet`).tap();
    await screen(`heading ${detent} sheet`, 'text Sheet text', 'button Close sheet');
    await button('Close sheet').tap();
    await status('closed: sheet');
  });
}

await step('sheet that leaves the page usable', async () => {
  await button('Interactive sheet').tap();
  await expect(button('Close sheet')).toBeVisible();
  await expect(button('Alert')).toBeVisible();
  const sheet = app.getByRole('sheet');
  expect(await sheet.getByRole('button').allTextContents()).toEqual(['Close sheet']);
  await expect(sheet.getByRole('navigationBar').getByRole('heading')).toHaveText('Interactive sheet');
  await expect(app.getByRole('navigationBar')).toHaveCount(2);
  const barIn = view => objc.send(view, 'isKindOfClass:', objc.class('UINavigationBar')) ? view :
    [...Array(Number(objc.send(objc.send(view, 'subviews'), 'count'))).keys()].map(i => barIn(objc.send(objc.send(view, 'subviews'), 'objectAtIndex:', i))).find(Boolean);
  const bar = barIn(objc.send(objc.send(objc.send(objc.send('UIApplication', 'sharedApplication'), 'keyWindow'), 'rootViewController'), 'view'));
  objc.send(bar, 'setHidden:', true);
  expect(await app.snapshot()).toMatch(/^sheet:\n  navigationBar:/);   // its bar comes first, as a page's does
  objc.send(bar, 'setHidden:', false);
  await button('Close sheet').tap();
  await expect(button('Close sheet')).toHaveCount(0);
});

await step('two lists side by side', async () => {
  const window = objc.send(objc.send('UIApplication', 'sharedApplication'), 'keyWindow');
  const lists = ['Left', 'Right'].map((name, i) => {
    const list = objc.send(objc.send('UIView', 'alloc'), 'initWithFrame:', { x: 200 * i, y: 100, width: 200, height: 60 });
    objc.send(list, 'setAccessibilityContainerType:', 2);
    for (const [j, row] of ['first', 'second'].entries()) {
      const label = objc.send(objc.send('UILabel', 'alloc'), 'initWithFrame:', { x: 0, y: 30 * j, width: 100, height: 30 });
      objc.send(label, 'setText:', `${name} ${row}`);
      objc.send(list, 'addSubview:', label);
    }
    objc.send(window, 'addSubview:', list);
    return list;
  });
  expect(await app.getByRole('list').nth(1).getByText('').allTextContents()).toEqual(['Right first', 'Right second']);
  expect(await app.snapshot()).toMatch(/list:\n.*Left first.*\n.*Left second.*\nlist:\n.*Right first/);
  lists.forEach(list => objc.send(list, 'removeFromSuperview'));
});

await step('an alert on a sheet on a sheet', async () => {
  await button('Stacked sheets').tap();
  await button('Second sheet').tap();
  await screen('text Second sheet text', 'button Alert on top', 'button Close second');
  await button('Alert on top').tap();
  await screen('text On top', 'button OK');
  await button('OK').tap();
  await button('Close second').tap();
  await screen('text First sheet', 'button Second sheet', 'button Close first');
  await button('Close first').tap();
  await expect(button('Alert')).toBeVisible();
});

await step('full screen cover', async () => {
  await button('Full screen cover').tap();
  await screen('text Cover text', 'button Close cover');
  await button('Close cover').tap();
  await status('closed: cover');
});

await step('popover', async () => {
  await button('Popover').tap();
  await screen('text Popover text', 'button Popover button');
  await button('Popover button').tap();
  await status('closed: popover');
});

part = 'menus';

await step('menu, opened by its label in a wide row, and the menu in it', async () => {
  await button('Menu').tap();
  await screen('button Copy', 'button Delete', 'button More');
  await app.getByRole('sheet').or(app.getByRole('menu')).getByRole('button', { name: 'More' }).tap();
  await screen('button More', 'button Nested');
  await button('Nested').tap();
  await status('menu: nested');
});

await step('a tap on what is behind a menu or a popover says so, and what closes it', async () => {
  for (const [name, kind, inside, how, close] of [
    ['Menu', 'menu', 'Copy', 'app.press("Escape")', () => app.press('Escape')],
    ['Popover', 'popover', 'Popover button', 'app.tap(x, y) beside it', () => app.tap(200, 800)],
  ]) {
    await button(name).tap();
    const snapshot = await app.snapshot();
    expect(snapshot).toMatch(new RegExp(`^${kind}:\\n  e\\d+ `));
    expect(snapshot).not.toContain('scrollTo');   // the page behind it goes on below, but is out of reach
    const start = Date.now();
    const e = await button('Alert').tap(kind === 'menu' ? {} : { timeout: 300 }).catch(e => e);
    expect(String(e?.message)).toContain(` button "Alert", behind an open ${kind}. ${how} closes the ${kind}`);
    expect(Date.now() - start).toBeLessThan(10000);
    expect(String(await expect(button('Alert')).toBeVisible({ timeout: 300 }).catch(e => e))).toMatch(new RegExp(`received: e\\d+ button "Alert", behind an open ${kind}`));
    if (kind === 'menu') {
      const start = Date.now();
      expect(String(await button('Alert').tap({ timeout: 2000 }).catch(e => e))).toContain('behind an open menu');
      expect(Date.now() - start).toBeGreaterThan(1999);
    }
    expect(String(await button('Nowhere').tap({ timeout: 300 }).catch(e => e))).toContain('no element matches');
    await expect(button(inside)).toBeVisible();
    await close();
    await expect(button(inside)).toHaveCount(0);
    await button('Alert').tap();
    await button('Cancel').tap();
    await status('alert: cancel');
  }
});

await step('context menu', async () => {
  await app.getByText('Hold me').longPress();
  await expect(button('Mute')).toBeVisible();
  await expect(button('Alert')).toHaveCount(0);
  await button('Pin').tap();
  await status('context: pin');
});

await step('a tap goes to the middle of a card, and to a button on it by its ref', async () => {
  const last = text => expect(app.getByTestId('last')).toHaveText(`Last: ${text}`);
  await button('Taps').tap();
  for (const [id, what] of [['merged', 'card'], ['named', 'card'], ['tappable', 'card'], ['poster', 'card'], ['plain', 'plain'], ['gesture', 'gesture'], ['tile', 'tile'],
    ['unnamed', 'unnamed']]) {
    await app.getByTestId(id).tap();
    await last(what);
  }
  const card = await app.getByTestId('merged').info();
  await app.ref(card.parts.find(p => p.name === 'Mark as done').ref).tap();
  await last('mark');
  for (const missed of [button('Mark as done').nth(3), app.getByRole('group', { name: 'Wall' }).getByRole('button', { name: 'Mark as done' })]) {
    expect(await missed.tap({ timeout: 100 }).catch(e => e.message)).toMatch(within('Mark as done', 'Poster', 'poster'));
  }
  for (const id of ['tappable', 'poster']) {
    await app.getByTestId(id).tap();
    await last('card');
    await app.ref((await app.getByTestId(id).info()).parts[0].ref).tap();
    await last('mark');
  }
  await app.getByTestId('BackButton').tap();
});

await step('a button of an alert takes a tap right after one in a field of it', async () => {
  await button('Taps').tap();
  for (let i = 0; i < 3; i++) {
    await button('Plain').tap();
    await button('Sign in').tap();
    const alert = app.getByRole('dialog', { name: 'Sign in' });
    await alert.getByRole('textbox').nth(1).fill('pass');
    await alert.getByRole('button', { name: 'Log in' }).tap();
    await expect(app.getByTestId('last')).toHaveText('Last: signed in');
  }
  await app.getByTestId('BackButton').tap();
});

await step('diff: only what changed, and refs that last', async () => {
  await app.snapshot();
  const none = await app.snapshot({ diff: true });
  expect(none).toBe('(no change)');
  const { ref } = await button('Taps').info();
  await button('Taps').tap();
  await app.snapshot();
  const { ref: plain } = await button('Plain').info();
  await button('Plain').tap();
  expect(await app.snapshot({ diff: true })).toMatch(/^~ e\d+ text "Last: plain" #last$/);
  await app.getByTestId('BackButton').tap();
  expect((await button('Taps').info()).ref).toBe(ref);
  await button('Taps').tap();
  expect((await button('Plain').info()).ref).toBe(plain);   // the page is a new one
  await app.getByTestId('BackButton').tap();
});

await step('a window without a root view controller', async () => {
  await button('Bare window').tap();
  await status('bare window');
  await button('Alert').tap();
  await button('Cancel').tap();
  await status('alert: cancel');
});

part = 'pages';

await step('nested pages', async () => {
  await app.scrollTo(button('Nested'));
  await button('Nested').tap();
  await button('Deeper').tap();
  await button('Deeper').tap();
  await screen('button Level 2', 'heading Level 3', 'text Level 3');
  expect(String(await button('Back').tap({ timeout: 300 }).catch(e => e))).toMatch(/Similar: e\d+ button "Level 2" #BackButton/);
  expect(String(await app.getByTestId('zq').tap({ timeout: 300 }).catch(e => e))).toContain('Nothing on screen has a similar identifier');
  expect(String(await app.getByTestId('BckButton').tap({ timeout: 300 }).catch(e => e))).toMatch(/Similar: e\d+ button "Level 2" #BackButton/);
  for (const level of [2, 1]) {
    await app.getByTestId('BackButton').tap();
    await expect(app.getByRole('heading', { name: `Level ${level}` })).toBeVisible();
  }
  await app.getByTestId('BackButton').tap();
});

await step('web view', async () => {
  await button('Web').tap();
  await expect(app.getByRole('heading', { name: 'Web heading' })).toBeVisible();
  await expect(app.getByRole('link', { name: 'web link' })).toBeVisible();
  await button('Press me').tap();
  await expect(button('Pressed')).toBeVisible();
  const { x, y, width, height } = await app.getByText('Tap twice').boundingBox();
  await app.tap(x + width / 2, y + height / 2, { settle: false });
  await sleep(50);
  await app.tap(x + width / 2, y + height / 2);
  await expect(app.getByText('Tapped twice')).toBeVisible();
  await app.getByRole('textbox', { name: 'Web field' }).fill('typed');
  await expect(app.getByRole('textbox')).toHaveValue('typed');
  await app.getByTestId('BackButton').tap();
});

await step('search', async () => {
  await button('Search').tap();
  await app.getByRole('searchfield').fill('an');
  await expect(app.getByText('Banana')).toBeVisible();
  await expect(app.getByText('Apple')).toHaveCount(0);
  await button('Close').tap();
  await expect(app.getByText('Apple')).toBeVisible();
  await app.getByTestId('BackButton').tap();
});

await step('a tap on a row opens its page, not the button at its end', async () => {
  await app.scrollToEnd();
  await button('Links').tap();
  for (const missed of [button('Done'), button('Done').last()]) {
    expect(await missed.tap({ timeout: 100 }).catch(e => e.message)).toMatch(within('Done', 'Short', 'link'));
  }
  expect(await app.scrollTo(button('Done')).catch(e => e.message)).toMatch(within('Done', 'Short', 'link'));
  const elsewhere = app.getByTestId('elsewhere').getByRole('button', { name: 'Done' });
  expect(await app.scrollTo(elsewhere).catch(e => e.message)).toMatch(/isn't on the way to the end\. { edge: "top" } looks above$/);
  await app.getByTestId('link').getByRole('button', { name: 'Done' }).tap();
  await expect(app.getByRole('heading', { name: 'mark', exact: true })).toBeVisible();
  await app.getByTestId('link').tap();
  await expect(app.getByText('Opened')).toBeVisible();
  await app.getByTestId('BackButton').tap();
  await app.getByTestId('BackButton').tap();
});

await step('a tap on what a banner covers says so', async () => {
  await app.scrollToEnd();
  await button('Banner').tap();
  for (const covered of [button('Small row'), app.getByText('Small text')]) {
    const e = await covered.tap({ timeout: 500 }).catch(e => e);
    expect(String(e?.message)).toContain('is covered by "Banner"');
  }
  await expect(app.getByRole('heading', { name: 'none', exact: true })).toBeVisible();
  await app.getByTestId('BackButton').tap();
});

await step('a tap waits for a panel in another window to go, and says so if it stays', async () => {
  await app.scrollTo(button('Panel'));
  await button('Panel').tap();
  const last = name => expect(app.getByRole('heading', { name, exact: true })).toBeVisible();
  await button('Panel for a second').tap();
  await button('Below').tap();
  await last('below');
  await button('Panel that stays').tap();
  const e = await button('Below').tap({ timeout: 500 }).catch(e => e);
  expect(String(e?.message)).toContain('is covered by "Notice"');
  await last('none');
  await button('Close panel').tap();
  await button('Below').tap();
  await last('below');
  await app.getByTestId('BackButton').tap();
});

await step('the end of a page that is still loading is where it ends then', async () => {
  await app.scrollTo(button('Loading'));
  await button('Loading').tap();
  await app.route('**/lines', async route => {
    await sleep(3000);   // longer than an action waits for the screen to stand still
    await route.fulfill({ body: '' });
  });
  const { x, y, width, height } = await button('Load').boundingBox();
  await app.tap(x + width / 2, y + height / 2, { settle: false });
  expect(await app.scrollToEnd()).toBe(true);
  expect(await app.getByText('Line 59').isVisible()).toBe(true);
  expect(await app.scrollToEnd({ timeout: 50 })).toBe(true);   // there already
  await app.getByTestId('BackButton').tap();
});

part = 'rows';

await step('a snapshot and a missing element tell how many rows a list has off screen', async () => {
  const hints = async () => (await app.snapshot()).match(/\(\d+ more rows? .*/g);
  await app.scrollToEnd({ edge: 'top' });
  const [below, ...others] = await hints();
  expect(others).toEqual([]);
  expect(below).toMatch(/^\(\d+ more rows below: app\.scrollTo\(locator\) gets there\)$/);
  const error = await button('Surfaces').tap({ timeout: 100 }).catch(e => e.message);
  expect(error).toContain(below);
  await app.scrollToEnd();
  expect((await hints()).join()).toMatch(/^\(\d+ more rows above: app\.scrollTo\(locator, \{ edge: "top" \}\) gets there\)$/);
  await button('Pinned').tap();
  expect(await app.snapshot()).toMatch(/more off screen: .* lists them\)$/);   // and nothing else
  await app.getByTestId('BackButton').tap();
  await app.scrollToEnd({ edge: 'top' });
});

await step('rows below a floating tab bar', async () => {
  await app.swipe(200, 700, 200, 200);
  await button('Bar').tap();
  await expect(app.getByRole('tab', { name: 'Other' })).toBeVisible();
  const { frame: bar } = await app.getByRole('tab', { name: 'Rows' }).info();
  const rows = (await app.ax.elements({ all: true })).filter(e => /^Row \d/.test(e.name));
  const covered = rows.filter(e => e.tapPoint && e.tapPoint.y > bar.y && e.tapPoint.y < bar.y + bar.height);
  if (!covered.length) {
    throw new Error('no row is below the tab bar');
  }
  for (const { name } of [...covered, rows[rows.length - 1]]) {
    await button(name).tap();
    await expect(app.getByRole('heading', { name: name.toLowerCase(), exact: true })).toBeVisible();
  }
  await expect(app.getByText('Other tab')).toHaveCount(0);
  await app.getByRole('tab', { name: 'Switches' }).tap();
  for (const { name } of (await app.ax.elements()).filter(e => e.role === 'switch')) {
    await app.getByRole('switch', { name, exact: true }).tap();
    await expect(app.getByRole('heading', { name: name.toLowerCase(), exact: true })).toBeVisible();
  }
  await app.getByTestId('BackButton').tap();
});

await step('rows at the edge of a floating search field, which takes touches beside it', async () => {
  await app.scrollToEnd();
  await button('Search bar').tap();
  const { y } = await app.getByRole('searchbox').boundingBox();
  let beside;
  for (let i = 0; i < 20 && !beside; i++) {
    await app.swipe(200, 400, 200, 385);
    beside = (await app.ax.elements()).find(e => /^Row/.test(e.name) && e.tapPoint?.y > y - 25 && e.tapPoint.y < y - 12);
  }
  if (!beside) {
    throw new Error('no row has its middle beside the search field');
  }
  await button(beside.name).tap();
  await expect(app.getByRole('heading', { name: beside.name.toLowerCase(), exact: true })).toBeVisible();
  await app.getByTestId('BackButton').tap();
});

await step('taps get to rows below a button that SwiftUI draws over them', async () => {
  await app.scrollToEnd();
  await button('Pinned').tap();
  const { frame: pinned } = await button('Pinned button').info();
  const rows = (await app.ax.elements({ all: true })).filter(e => /^Row \d/.test(e.name));
  const covered = rows.filter(e => e.tapPoint && e.frame.y + e.frame.height > pinned.y);
  if (!covered.some(e => e.role === 'button' && e.tapPoint.y > pinned.y && e.tapPoint.y < pinned.y + pinned.height)) {
    throw new Error('no row is below the pinned button');
  }
  const far = await app.getByText('Row 1', { exact: true }).dragTo(app.getByText('Row 40')).catch(e => e);
  expect(String(far?.message)).toContain("don't fit on the screen");
  for (const { role, name } of [...covered, rows[rows.length - 1]]) {
    await app.getByRole(role, { name, exact: true }).tap();
    await expect(app.getByRole('heading', { name: name.toLowerCase(), exact: true })).toBeVisible();
  }
  await app.getByTestId('BackButton').tap();
});

await step('rows that a short list cuts off are off screen, and taps scroll to them', async () => {
  await app.scrollToEnd();
  await button('Clipped').tap();
  await expect(button('Row 2')).toBeVisible();
  await expect(button('Row 9')).toBeHidden();
  await button('Row 9').tap();
  await expect(app.getByRole('heading', { name: 'row 9', exact: true })).toBeVisible();
  await app.getByTestId('BackButton').tap();
});

await step('a tap on a row that has scrolled below the status bar chooses it', async () => {
  await app.scrollToEnd({ edge: 'top' });
  await app.swipe(200, 500, 200, 430, { duration: 1000 });   // the large title is gone, and no longer moves the rows
  let list = objc.send(objc.send(objc.send('UIApplication', 'sharedApplication'), 'keyWindow'), 'hitTest:withEvent:', { x: 200, y: 450 }, null);
  while (!objc.send(list, 'isKindOfClass:', objc.class('UIScrollView'))) {
    list = objc.send(list, 'superview');
  }
  const { x, y } = objc.send(list, 'contentOffset');
  objc.send(list, 'setContentOffset:animated:', { x, y: y + (await button('Alert').info()).frame.y }, false);
  expect((await button('Alert').info()).frame.y).toBeLessThan(10);
  await button('Alert').tap();
  await button('Cancel').tap();
  await status('alert: cancel');
});

part = 'moves';

await step('rows and tiles that a drag moves, and a row that a swipe opens', async () => {
  await app.scrollToEnd();
  await button('Drag').tap();
  const text = name => app.getByText(name, { exact: true });
  const rows = expected => expect(app.getByTestId('rows')).toHaveText(expected);
  await text('Row 1').dragTo(text('Row 3'));
  await rows('Row 2, Row 3, Row 1, Row 4');
  await text('Row 1').dragTo(text('Row 2'));
  await rows('Row 1, Row 2, Row 3, Row 4');
  await app.snapshot();
  await text('Cell 1').dragTo(text('Cell 3'));
  expect(await app.snapshot({ diff: true })).toMatch(/^(?![+~])[^]*Cell 2"[^]*Cell 3"[^]*Cell 1"[^]*Cell 4"/);
  expect(await app.snapshot({ diff: true })).toBe('(no change)');
  await text('Cell 4').tap();
  expect(await app.snapshot({ diff: true })).toMatch(/group "Chosen: 3":\n +e\d+ text "Cell 2"/);
  const cells = (await app.ax.elements()).filter(e => /^Cell/.test(e.name)).sort((a, b) => a.frame.y - b.frame.y);
  expect(cells.map(e => e.name).join()).toBe('Cell 2,Cell 3,Cell 1,Cell 4');
  await text('Tile').dragTo(app.getByTestId('box'));
  await expect(app.getByTestId('box')).toHaveText('Box: a tile');
  await text('Row 2').swipe('left');
  await button('Delete').tap();
  await rows('Row 1, Row 3, Row 4, Row 5');
  await app.getByTestId('BackButton').tap();
});

await step('a button and a menu on a card in a lazy stack', async () => {
  await app.scrollToEnd();
  await button('Cards').tap();
  const last = name => expect(app.getByRole('heading', { name, exact: true })).toBeVisible();
  await button('Mark 2').tap();
  await last('mark 2');
  await button('More 1').tap();
  await button('Later').tap();
  await last('later');
  await button('Card 1').tap();
  await last('card 1');
  await app.getByTestId('BackButton').tap();
});

await step('actions that only VoiceOver names', async () => {
  await app.scrollToEnd();
  await button('Actions').tap();
  const open = parseInt(objc.send(objc.send('UIDevice', 'currentDevice'), 'systemVersion')) < 27 ? ['Archive'] : ['Archive', 'Open'];   // what a tap does is an action too since iOS 27
  expect((await app.snapshot()).replace(/^( *)e\d+ /gm, '$1').split('#log\n')[1]).toBe(`text "Letter" actions="Share, Pin, Delete"
button "Open" actions="${open.join(', ')}"
  button "Mark as done" #circle
heading "Header"
text "Swiped cell" actions="Move"
heading "Own"
element "Own cell" actions="Move, Rename, Copy, Copy"`);
  const text = name => app.getByText(name, { exact: true }), log = text => expect(app.getByTestId('log')).toHaveText(text);
  const fails = async (action, why) => expect(await action.then(() => 'it was done', String)).toContain(why);
  expect((await button('Open').info()).actions).toEqual([...open, 'Mark as done']);
  await fails(text('Letter').action('Move'), 'actions="Share, Pin, Delete" has no action "Move"');
  for (const [of, name, what] of [[text('Letter'), 'Share', 'shared'], [text('Letter'), 'Delete', 'deleted'], [button('Open'), 'Mark as done', 'marked'],
                                  [text('Swiped cell'), 'Move', 'moved'], [text('Own cell'), 'Move', 'moved'], [text('Own cell'), 'Rename', 'renamed by Rename']]) {
    await of.action(name);
    await log(what);
  }
  await fails(button('Open').action('Close'), `actions="${[...open, 'Mark as done'].join(', ')}" has no action "Close"`);
  await fails(text('Own cell').action('Copy'), 'has 2 actions "Copy"');
  await app.getByTestId('BackButton').tap();
});

console.log('all steps passed');
