#!/bin/zsh -f
# check: own-server parts=widget,activity timeout=300 slow
# check: covers=activity:src/sim/simns/names.c,src/sim/simns/jobs.c,src/sim/shims/app/backboard/endpoint.m covers=src/sim/shims/runningboardd/,src/sim/shims/linkd/,src/sim/shims/widgets/,src/sim/shims/app/springboard/
# The runtime's SpringBoard shows its Home Screen, with the app's widget and Live Activity, its Lock Screen and what is
# pulled down over the app (docs/springboard.md). The first menu on a new device already has the sizes of the
# widget, whose extension takes its time to start.
set -e
WIDGETS_START=3 skyroom run --detach -p $PROFILE --set springboard=on $APPS/Around.app
said() {
  skyroom logs Around -p $PROFILE -n 1000 | grep -qF "event: $1" && return
  echo "FAIL the app didn't say: $1"
  skyroom logs Around -p $PROFILE -n 1000 | grep "event:"
  exit 1
}

if [[ ${PART:-widget} == widget ]]; then
skyroom eval Around --timeout 200 "
  const icon = springboard.getByRole('element', { name: 'Around', exact: true });
  const small = springboard.getByRole('button', { name: 'Small widget' });
  const state = async expected => {
    for (let i = 0; i < 50 && (await system.state()).state !== expected; i++) {
      await sleep(100);
    }
    expect((await system.state()).state).toBe(expected);
  };

  await system.background();
  await icon.longPress({ timeout: 60000 });
  await expect(small).toBeVisible();
  await springboard.getByRole('button', { name: 'Bake a cake' }).tap();
  await state('active');
  await system.background();
  await icon.tap();
  await state('active');

  await system.background();
  await icon.longPress();
  await small.tap();
  const cakes = n => expect(springboard.getByText('Cakes: ' + n, { exact: true })).toBeVisible({ timeout: 20000 });
  await cakes(0);
  for (const n of [1, 2]) {
    await springboard.getByRole('button', { name: 'Bake' }).tap();
    await cakes(n);
  }
  await springboard.getByText('Cakes: 2').tap();
  await state('active');
"
said "shortcut bake"
said "url around://shelf"
fi
if [[ ${PART:-activity} == activity ]]; then
skyroom set Around -p $PROFILE layout-direction=ltr   # the app replaces itself with exec, and its extensions must still start
skyroom eval Around --timeout 200 "
  const here = name => app.getByRole('button', { name, exact: true });
  const state = async expected => {
    for (let i = 0; i < 50 && (await system.state()).state !== expected; i++) {
      await sleep(100);
    }
    expect((await system.state()).state).toBe(expected);
  };

  await here('activity').tap();
  await system.background();
  const expanded = springboard.getByText('Sponge cake is in the oven');
  await springboard.getByRole('element', { name: /^oven.*12m$/i }).longPress({ timeout: 20000 });
  await expect(expanded).toBeVisible();
  await app.tap(200, 500);
  await expect(expanded).not.toBeVisible();
  await system.lock();
  await expect(springboard.getByText('Allow Live Activities from Around?')).toBeVisible();
  expect((await system.state()).locked).toBe(true);
  await app.swipe(200, 860, 200, 300, { duration: 250 });
  await expect(springboard.getByRole('element', { name: 'Around', exact: true })).toBeVisible();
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
said "activity state dismissed"
fi

made=($SKYROOM_DATA/var/db/lsd/SystemDataOnly-*(N)) kept=(${SKYROOM_LAUNCH_SERVICES:-$HOME/Library/Caches/com.tabonx.skyroom/LaunchServices}/*/$made[1]:t(N))
[[ -n $made && -n $kept ]] || { echo "FAIL LaunchServices' database of the runtime's apps isn't kept for the next SkyRoom"; exit 1; }
