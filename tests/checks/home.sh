#!/bin/zsh -f
# check: own-server timeout=300
# The runtime's SpringBoard shows its Home Screen, with the app's widget and Live Activity, its Lock Screen and what is
# pulled down over the app (docs/springboard.md).
set -e
simrun run --detach -p $PROFILE --set springboard=on $APPS/Around.app

simrun eval Around --timeout 200000 "
  const here = name => app.getByRole('button', { name, exact: true });
  const icon = springboard.getByRole('element', { name: 'Around', exact: true });
  const state = async expected => {
    for (let i = 0; i < 50 && (await system.state()).state !== expected; i++) {
      await sleep(100);
    }
    expect((await system.state()).state).toBe(expected);
  };

  await system.background();
  await icon.longPress({ timeout: 60000 });
  await springboard.getByRole('button', { name: 'Bake a cake' }).tap();
  await state('active');
  await system.background();
  await icon.tap();
  await state('active');

  await system.background();
  const small = springboard.getByRole('button', { name: 'Small widget' });
  for (let i = 0; i < 20; i++) {   // on a new device the widgets are found out first
    await icon.longPress();
    if (await small.isVisible()) {
      break;
    }
    await app.tap(200, 600);
    await sleep(1000);
  }
  await small.tap();
  const cakes = n => expect(springboard.getByText('Cakes: ' + n, { exact: true })).toBeVisible({ timeout: 20000 });
  await cakes(0);
  for (const n of [1, 2]) {
    await springboard.getByRole('button', { name: 'Bake' }).tap();
    await cakes(n);
  }
  await springboard.getByText('Cakes: 2').tap();
  await state('active');

  await here('activity').tap();
  await system.background();
  const expanded = springboard.getByText('Sponge cake is in the oven');
  await springboard.getByRole('element', { name: 'Oven, Filled, 12m' }).longPress({ timeout: 20000 });
  await expect(expanded).toBeVisible();
  await app.tap(200, 500);
  await expect(expanded).not.toBeVisible();
  await system.lock();
  await expect(springboard.getByText('Allow Live Activities from Around?')).toBeVisible();
  expect((await system.state()).locked).toBe(true);
  await app.swipe(200, 860, 200, 300, { duration: 250 });
  await expect(springboard.getByRole('button', { name: 'Bake' })).toBeVisible();
  expect((await system.state()).locked).toBe(false);

  await system.foreground();
  await system.lock();
  await app.swipe(200, 860, 200, 300, { duration: 250 });
  await state('active');
  await here('activity-end').tap();

  for (const [x, shown] of [[80, springboard.getByText(/day \\d/)], [360, springboard.getByRole('button', { name: 'Power' })]]) {
    await app.swipe(x, 3, x, 600, { duration: 300 });
    await expect(shown).toBeVisible();
    await system.foreground();
    await expect(shown).not.toBeVisible();
  }
"
events=$(simrun logs Around -p $PROFILE -n 1000 | grep "event:")
for event in "shortcut bake" "url around://shelf" "activity state dismissed"; do
  if ! grep -qF "event: $event" <<< $events; then
    echo "FAIL the app didn't say: $event"
    echo $events
    exit 1
  fi
done
