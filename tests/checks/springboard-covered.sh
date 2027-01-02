#!/bin/zsh -f
# check: own-server timeout=200 slow
# check: covers=src/sim/shims/app/script/ui.m,src/sim/shims/app/springboard/client.m,src/sim/shims/app/springboard/shell.m,src/sim/shims/app/springboard/content.m,tests/apps/around/
# Over an app in an endless animation, in which it gets no touch itself, SpringBoard gets its own (docs/springboard.md).
set -e
said() {
  for i in {1..50}; do
    skyroom logs Around -p $PROFILE -n 1000 | grep -qF -- "$1" && return
    sleep 0.2
  done
  echo "FAIL the app didn't say: $1"
  skyroom logs Around -p $PROFILE -n 1000 | grep "event:"
  exit 1
}

skyroom run --detach -p $PROFILE --set springboard=on $APPS/Around.app -pulse -do location
skyroom eval Around --timeout 100 "
  await springboard.getByRole('button', { name: 'Allow While Using App' }).waitFor({ timeout: 50000 });
  const covered = await app.getByRole('button', { name: 'speech' }).tap({ timeout: 300 }).catch(e => String(e));
  if (!/covered by what iOS shows/.test(covered)) { throw new Error('a tap below an alert says: ' + covered); }
  await app.set({ animations: 0.1 });   // the alert takes seconds to go, and gets no tap meanwhile
  await springboard.getByRole('button', { name: 'Allow While Using App' }).tap({ timeout: 50000 });
  await expect(springboard.getByRole('button', { name: 'Allow While Using App' })).not.toBeVisible();
  for (const touch of [() => app.tap(200, 300), () => app.tap(80, 5), () => app.swipe(80, 5, 300, 5)]) {
    const blocked = await touch().catch(e => String(e));
    if (!/UIKit drops a touch/.test(blocked)) { throw new Error(touch + ' on an animated view says: ' + blocked); }
  }
  await app.set({ animations: 'default' });
  await app.swipe(80, 5, 80, 600);
  await expect(springboard.getByText(/^[A-Z][a-z]+day\\b/)).toBeVisible();"
said "event: location authorization 4"
