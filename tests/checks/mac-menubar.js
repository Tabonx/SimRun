// check: app=MacTest timeout=120 any-runtime macos
// check: covers=src/mac/status.m,src/mac/ax.m,src/mac/menus.m,src/mac/input.m,src/mac/ui.m,src/script/js/,tests/apps/mactest/
// The app's items in the right of the menu bar: a script sees them, and opens what is behind each.

const probe = (method, ...args) => objc.send('Probe', method, ...args);
const text = async () => (await app.snapshot()).replace(/^( *)e\d+ /gm, '$1');
const button = name => app.getByRole('button', { name });
const item = name => app.getByRole('menuitem', { name });
const did = app.getByTestId('did');
const types = async text => {   // into the ordinary window
  await app.getByRole('textbox', { name: 'Text' }).fill(text);
  await app.press('Meta+a');   // an error if no window is key
};

probe('openWindow:', 'input');
await app.waitForIdle();
expect(await text()).not.toContain('menubar');
probe('menuBar:', true);
await app.waitForIdle();
const bar = `
menubar:
  button "Mail"
  button "Disk"
  button "MACTEST"`;
expect((await text()).slice(-bar.length)).toBe(bar);

expect(await button('Mail').hover().catch(String)).toContain('has no place for the pointer');

// ---- a menu
await button('Mail').tap();
expect(await text()).toBe(`menu:
  menuitem "Send" disabled
  menuitem "Check Now" shortcut=Meta+K
  menu "Accounts":
    menuitem "Work"`);
await item('Check Now').tap();
await expect(did).toHaveText('checked');
await button('Mail').tap();
await item('Work').tap();
await expect(did).toHaveText('work');
await button('Mail').tap();
await app.press('ArrowDown');
await app.press('Enter');
await expect(did).toHaveText('checked');

// ---- a window, until the next click on its item or on another one
await button('Disk').tap();
await expect(app.getByText('120 GB free')).toBeVisible();
await button('Clean').tap();
await expect(did).toHaveText('cleaned');
await button('Disk').tap();
await expect(app.getByText('120 GB free')).not.toBeVisible();
await types('after the window');
await button('Disk').tap();
await types('beside the window');
await button('Disk').tap();
await button('Disk').dblclick();
await expect(app.getByText('120 GB free')).not.toBeVisible();
await button('Disk').tap();
await button('Details').tap();
await app.getByRole('checkbox').first().tap();
await app.getByRole('window', { name: 'Controls' }).close();
await button('Disk').tap();
await expect(button('Clean')).toBeVisible();

// ---- an action of the app's own
await button('MACTEST').tap();
await expect(did).toHaveText('timer click');
await expect(button('Clean')).not.toBeVisible();
await button('Start').tap();
await expect(did).toHaveText('started');
await types('after the popover');
await button('MACTEST').click({ button: 'right' });
await expect(did).toHaveText('timer right click');

probe('menuBar:', false);
await app.waitForIdle();
expect(await text()).not.toContain('menubar');
