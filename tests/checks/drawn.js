// check: app=Drawn
// check: covers=src/script/js/,src/sim/shims/app/script/
// An app that draws its list itself, as Flutter does, has a scroll view over it that only VoiceOver uses. A touch goes through it,
// and the app hears that it is scrolled only if iOS scrolls it.
const title = app.getByRole('text');

await app.getByRole('button', { name: 'Row 3', exact: true }).tap();
await expect(title).toHaveText('Tapped row 3');
expect(await app.snapshot()).toMatch(/\(it scrolls on below, past what is listed/);

await app.scrollTo(app.getByRole('button', { name: 'Row 60', exact: true }));
await app.getByRole('button', { name: 'Row 60', exact: true }).tap();
await expect(title).toHaveText('Tapped row 60');

expect(await app.scrollToEnd()).toBe(true);
await expect(app.getByText('Row 199')).toBeVisible();
expect(await app.snapshot()).toMatch(/\(it scrolls on above, past what is listed/);
await app.scrollToEnd({ edge: 'top' });
await expect(app.getByRole('button', { name: 'Row 0', exact: true })).toBeVisible();

// one finger, all the way
await app.swipe(100, 600, 100, 300);
await expect(title).toHaveText('Dragged 300 up, 0 down');
await app.swipe(100, 600, 200, 300, 100, 500, 100, 480, { duration: 100 });
await expect(title).toHaveText('Dragged 320 up, 200 down');
for (const way of [[], [100, 600], [100, 600, 100], [100, 600, 100, 300, 100], [100, 600, 100, '300'], [100, 600, 100, NaN]]) {
  const error = await app.swipe(...way).then(() => 'none', e => String(e));
  expect(error, way.join()).toMatch(/^TypeError: .* points on the screen/);
}
