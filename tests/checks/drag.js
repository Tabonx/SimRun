// check: app=DragTest
// check: covers=src/sim/shims/app/drag/
// A drag ends only once the target has its data, also in an app that has turned animations off.
for (const [animations, source] of [[true, 'Drag me'], [false, 'Ended after the drop']]) {
  objc.send('UIView', 'setAnimationsEnabled:', animations);
  await app.getByText(source).dragTo(app.getByText(/^(Drop here|Dropped:)/));
  await expect(app.getByText(/^Ended/)).toHaveText('Ended after the drop');
  await expect(app.getByText(/^Dropped:/)).toHaveText(/dragged text/);
}
