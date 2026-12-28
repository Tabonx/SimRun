// check: app=Overlays
// animations.js — the setting `animations`: what it slows and shortens, what it leaves alone, and that scripts wait for it.

const button = name => app.getByRole('button', { name, exact: true });
const speed = app.getByTestId('speed');
const measure = async animations => {
  await app.set({ animations });
  await button('Measure').tap();
  await expect(speed).toHaveText(/started/, { timeout: 30000 });
  const text = await speed.text();
  console.log(`${animations}: ${text}`);
  expect(text).toMatch(/ started first second$/);
  return Object.fromEntries([...text.matchAll(/(\w+) (\d+)/g)].map(([, name, ms]) => [name, +ms]));
};

await app.scrollTo(button('Speed'));
await button('Speed').tap();

const slow = await measure(0.1);
for (const name of ['uikit', 'swiftui', 'sheet']) {
  expect(slow[name]).toBeGreaterThan(4000);
  expect(slow[name]).toBeGreaterThan(slow.timer);
}

const instant = await measure('instant');
for (const name of ['uikit', 'swiftui']) {
  expect(instant[name]).toBeLessThan(instant.timer);
}
expect(instant.laps).toBeLessThan(100);   // with animations off it would be 100,000: a pulse that restarts when it completes

const normal = await measure('default');
for (const name of ['uikit', 'swiftui']) {
  expect(normal[name]).toBeGreaterThan(450);
  expect(normal[name]).toBeLessThan(slow[name]);
}
expect(app.settings()).toEqual({});

for (const animations of ['fast', 0, 21, '0.1x']) {
  const problem = await app.set({ animations }).then(() => 'none', e => e.message);
  expect(problem).toBe(`animations can't be ${animations}; it is a speed from 0.05 to 20 (0.1 is ten times slower), instant or default`);
}
expect(app.settings()).toEqual({});

await app.getByTestId('BackButton').tap();
await app.scrollTo(button('Large sheet'), { edge: 'top' });
await app.set({ animations: 0.1 });
const start = Date.now();
await button('Large sheet').tap();
expect(Date.now() - start).toBeGreaterThan(4000);   // it takes 5 s
expect(await app.snapshot()).toMatch(/Close sheet/);
app.setDefaultTimeout(2000);
const { x, y, width, height } = await button('Close sheet').boundingBox();
await app.tap(x + width / 2, y + height / 2, { settle: false });
await expect(button('Close sheet')).toHaveCount(0);
await app.waitForIdle();
expect(await app.waitForIdle({ timeout: 500 })).toBe(true);   // less than the second in which a slowed animation may pause

return 'all steps passed';
