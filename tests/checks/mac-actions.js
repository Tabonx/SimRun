// check: app=MacTest any-runtime macos
// check: covers=src/mac/ax.m,src/script/js/,tests/apps/mactest/
// The actions that an app names for VoiceOver (tests/apps/mactest/Actions.swift): a script sees and runs them, those of a row once.

objc.send('Probe', 'putAway::', 'MacTest', 'close');
objc.send('Probe', 'openWindow:', 'actions');
await app.waitForIdle();
const row = name => app.getByRole('row', { name }), button = name => app.getByRole('button', { name });
const did = text => expect(app.getByTestId('did')).toHaveText(text);
const fails = async (action, why) => expect(await action.then(() => 'it was done', String)).toContain(why);

expect((await app.snapshot()).replace(/^( *)e\d+ /gm, '$1')).toBe(`window "Actions" (key):
  text "nothing" #did
  button "Offer" actions="Archive"
  button "Plain"
  list:
    row "Nested" actions="Tidy"
    row "Letter, new" actions="Pin, Delete, Share"
      button "Info" actions="Share"
    row "Photo, new" actions="Pin, Delete, Share"
      button "Info" actions="Share"
  button "Tile"
    button "Bin" actions="Delete"
  group "Card" actions="Move up":
    text "First"
    text "Last"
  table:
    row "Cell, Note, Own" actions="Move, Archive, Rename, Copy, Copy"
      text "Left" actions="Copy" #Left
      text "Right" actions="Copy" #Right
      button "Press" actions="Copy"`);
expect((await row('Photo').info()).actions).toEqual(['Pin', 'Delete', 'Share']);
expect((await button('Plain').info()).actions).toEqual([]);

for (const [of, name, what] of [[button('Offer'), 'Archive', 'archived'], [row('Photo'), 'Share', 'shared Photo'], [row('Photo'), 'Pin', 'pinned Photo'],
                                [row('Letter'), 'Delete', 'deleted Letter'], [row('Cell'), 'Move', 'moved'],
                                [row('Nested'), 'Tidy', 'tidied'], [row('Cell'), 'Archive', 'archived the cell'],
                                [app.getByTestId('Right'), 'Copy', 'copied Right'], [button('Press'), 'Copy', 'copied Press'], [app.getByRole('group', { name: 'Card' }), 'Move up', 'moved up']]) {
  await of.action(name);
  await did(what);
}
await row('Cell').action('Rename');   // which asks in an alert first
await app.getByRole('dialog').getByRole('button').tap();
await did('renamed');

await fails(row('Cell').action('Renam'), 'row "Cell, Note, Own" actions="Move, Archive, Rename, Copy, Copy" has no action "Renam"');
await fails(button('Plain').action('Archive'), 'button "Plain" has no action "Archive"');
await fails(row('Cell, Note, Own').action('Copy'), 'has 2 actions "Copy"');
