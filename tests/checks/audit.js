// check: app=Overlays timeout=120
// check: covers=src/script/js/audit.js,src/host/skyroomd/inspector/texts.,src/host/skyroomd/inspector/contrast.,src/sim/shims/app/script/axtap.m,tests/apps/overlays/
// app.audit() in an iOS app (tests/checks/mac-elements.js has the one in a macOS app): it finds the mistakes of the page Audit in the
// Overlays app, and nothing in what only looks like one.

const faint = (locator, contrast, color) => `app.${locator} has a text with the contrast ${contrast}, ${color} on #FFFFFF, and WCAG wants 4.5, or 3 if it is large`;
const step = async (name, f) => {
  await f();
  console.log(`ok  ${name}`);
};

await step('a page without mistakes', async () => {
  expect(await app.audit()).toEqual([]);
});

await step('each kind of mistake once', async () => {
  await app.scrollTo(app.getByRole('button', { name: 'Audit' }));
  await app.getByRole('button', { name: 'Audit' }).tap();
  expect(await app.audit()).toEqual([
    "app.getByRole('button').nth(2) has no name for VoiceOver",
    faint("getByRole('text', { name: 'Paid yesterday' })", 1.5, '#FFCC00'),
    'app.getByRole(\'button\', { name: \'Send a reminder\' }) has a title that doesn\'t fit, it is cut with "…"',
    "app.getByRole('button', { name: 'Fewer' }) takes touches only in 16 points of width and 16 points of height, at least 28 are needed and 44 are good",
  ]);
});

await step('a text that is fading is faint only for now', async () => {
  const label = objc.send(objc.send('UILabel', 'alloc'), 'init');
  objc.send(label, 'setText:', 'Fading');
  objc.send(label, 'setFrame:', { x: 20, y: 600, width: 200, height: 30 });
  objc.send(objc.send(objc.send('UIApplication', 'sharedApplication'), 'keyWindow'), 'addSubview:', label);
  objc.send(label, 'setAlpha:', 0.2);
  const ofLabel = async () => (await app.audit()).filter(line => line.includes('Fading'));
  expect(await ofLabel()).toEqual([faint("getByRole('text', { name: 'Fading' })", 1.6, '#CCCCCC')]);
  let alpha = 0.1, fades = true;
  const fade = () => {
    alpha += 0.002;
    objc.send(label, 'setAlpha:', alpha);
    if (fades) {
      setTimeout(fade, 20);
    }
  };
  fade();
  expect(await ofLabel()).toEqual([]);
  fades = false;
  expect(alpha).toBeLessThan(0.4);
  objc.send(label, 'removeFromSuperview');
});

await step('what is behind an alert is left out', async () => {
  await app.getByRole('button', { name: 'Ask' }).tap();
  await expect(app.getByText('Sure?')).toBeVisible();
  expect(await app.audit()).toEqual([]);
});
