// check: app=MacTest any-runtime macos
// check: covers=src/mac/drag.m,src/mac/input.m,src/script/js/,tests/apps/mactest/
// Drag and drop inside a macOS app: what the app and the script learn of one that is taken, refused, let go outside of the windows or cancelled.

const text = name => app.getByRole('window', { name: 'Lists' }).getByText(name, { exact: true });
const did = app.getByTestId('lists.did'), shelf = app.getByTestId('shelf');
const fails = async (f, re) => expect(await f().then(() => 'nothing', String)).toMatch(re);

objc.send('Probe', 'openWindow:', 'lists');
await app.waitForIdle();

// ---- SwiftUI: to another place in a list, and from one list to another
await text('One').dragTo(text('Three'), { targetPosition: { x: 5, y: 14 } });
await expect(app.getByTestId('order')).toHaveText('Two Three One Four');
await text('Four').dragTo(text('Two'), { targetPosition: { x: 5, y: 1 } });
await expect(app.getByTestId('order')).toHaveText('Four Two Three One');
await text('b').dragTo(text('Drop here'));
await expect(app.getByTestId('taken')).toHaveText('taken item b');

// ---- AppKit: all that the source and the destination are told
const parcel = text('Parcel'), taken = async () => {
  await parcel.dragTo(text('Shelf'));
  await expect(did).toHaveText('parcel 16 inside');
  await expect(shelf).toHaveText('entered over parcel concluded');
};
await taken();
await fails(() => parcel.dragTo(text('Files only')), /drag: nothing there takes what is dropped/);
await expect(did).toHaveText('parcel 0 inside');
await expect(shelf).toHaveText('left');
await taken();
await fails(() => parcel.dragTo(app.getByTestId('order')), /drag: nothing there takes what is dropped/);

const middle = ({ x, y, width, height }) => [x + width / 2, y + height / 2];
const from = middle(await parcel.boundingBox()), to = middle(await text('Shelf').boundingBox());
await fails(() => app.swipe(...from, -300, -300, { duration: 32 }), /the app dragged something out of its windows/);
await expect(did).toHaveText('parcel 0');

// ---- an alert that the drop opens, and a drag that begins before the mouse moves
for (const [answer, operation] of [['Replace', 16], ['Keep', 0]]) {
  await parcel.dragTo(text('Asks'));
  await app.getByRole('button', { name: answer }).tap();
  await expect(did).toHaveText(`parcel ${operation} inside`);
}
await text('In a card').tap();
await text('In a card').dragTo(text('Shelf'));
await expect(shelf).toHaveText('entered over card concluded');
await fails(() => text('In a card').dragTo(text('Files only')), /drag: nothing there takes what is dropped/);

const cancelled = app.swipe(...from, ...to, { duration: 1000 });
await expect(shelf).toHaveText('entered over');
await app.press('Escape');
await expect(shelf).toHaveText('left');
await expect(did).toHaveText('parcel 0 inside');
await cancelled;
await expect(shelf).toHaveText('left');
await taken();
