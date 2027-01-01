// check: app=MacTest timeout=120 any-runtime macos
// check: covers=src/mac/menus.m,src/mac/input.m,tests/apps/mactest/
// Menus that their delegates fill (tests/apps/mactest/Menus.swift): whoever looks sees the items, and a key finds those that it would in AppKit.

const probe = (method, ...args) => objc.send('Probe', method, ...args);
const heard = () => probe('heardByFillers');
const fails = async (key, why) => expect(await app.press(key).then(() => 'it was taken', String)).toContain(why);
const filled = async () => (await app.snapshot({ menuBar: true })).replace(/^( *)e\d+ /gm, '$1').split('\nmenu "Filled":\n')[1];
const item = name => app.getByRole('menuitem', { name });

probe('openWindow:', 'input');
await app.waitForIdle();
probe('fillMenus');

// ---- a key has those filled that don't know their shortcuts without the items, and opens none
await app.press('Meta+j');
expect(heard()).toBe('Updating fills, Updating chose Updated');
await app.press('Meta+i');
expect(heard()).toBe('Updating fills, Counting fills 0, Counting fills 1, Counting chose Counted 0');
await app.press('Meta+u');
expect(heard()).toBe('Answering answers');
await fails('Meta+y', 'nothing in the app takes Meta+Y');
const fill = 'Updating fills, Counting fills 0, Counting fills 1';   // for the key, and for the error
expect(heard()).toBe(`${fill}, ${fill}`);
await app.press('Meta+1');
heard();
await fails('Meta+9', '"Never", which is disabled');
expect(heard()).toBe(`${fill}, ${fill}`);

// ---- a look has each menu filled once, and closes it
const menus = counted => `  menu "Updating":
    menuitem "Updated" shortcut=Meta+J
  menu "Counting":
${counted}
  menu "Opening":
    menuitem "Opened" shortcut=Meta+Y
  menu "Answering":
    menuitem "Answered" shortcut=Meta+U`;
const three = `    menuitem "Counted 0" shortcut=Meta+I
    menuitem "Counted 1"
    menuitem disabled`;
expect(await filled()).toBe(menus(three));
expect(heard()).toBe('Updating fills, Counting fills 0, Counting fills 1, Opening opens, Opening closes, Answering fills');
await app.press('Meta+u');   // now that it has the item
expect(heard()).toBe('Answering answers');
probe('count:', -1);   // as many as there are
expect(await filled()).toBe(menus(three));
expect(heard()).not.toContain('Counting');
probe('count:', 1);
expect(await filled()).toBe(menus('    menuitem "Counted 0" shortcut=Meta+I'));
expect(await app.snapshot({ menuBar: true })).not.toContain('Services Settings');   // of the user's Mac

// ---- an item does what it does, also when its menu has lost it since
for (const name of ['Updated', 'Counted 0', 'Opened', 'Answered']) {
  await item(name).tap();
  await expect(app.getByTestId('did')).toHaveText(`chose ${name}`);
}

// ---- without a window
for (const title of ['Input', 'MacTest']) {
  probe('putAway::', title, 'close');
}
await app.waitForIdle();
probe('fillMenus');   // SwiftUI has made the menu bar anew
heard();
await app.press('Meta+i');
expect(heard()).toContain('Counting chose Counted 0');
await app.press('Meta+u');
expect(heard()).toBe('Answering answers');
await fails('Meta+k', 'nothing in the app takes Meta+K');
await fails('a', 'nothing in the app takes A');
await fails('Meta+9', '"Never", which is disabled');
