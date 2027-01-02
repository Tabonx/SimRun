#!/bin/zsh -f
# check: own-server parts=banners,touches timeout=400 slow=touches
# check: covers=src/script/js/springboard.js,src/sim/shims/app/springboard/,src/sim/shims/app/backboard/,tests/apps/around/
# check: covers=touches:src/script/js/springboard.js,src/sim/shims/app/springboard/,src/sim/shims/app/backboard/,tests/apps/around/
# The runtime's SpringBoard and daemons ask for permissions and show banners (docs/springboard.md).
set -e
skyroom run --detach -p $PROFILE --set springboard=on $APPS/Around.app
said() {
  for i in {1..50}; do
    skyroom logs Around -p $PROFILE -n 1000 | grep -qF -- "$1" && return
    sleep 0.2
  done
  echo "FAIL the app didn't say: $1"
  skyroom logs Around -p $PROFILE -n 1000 | grep "event:"
  exit 1
}

if [[ ${PART:-banners} == banners ]]; then
skyroom eval Around "expect(springboard.getByText('Nothing')).toBeVisible({ timeout: 100 })
return 1" > /dev/null 2>&1 && { echo "FAIL an assertion on SpringBoard that isn't awaited passes"; exit 1 }

skyroom eval Around --timeout 200 "
  const answer = async (button, name) => {
    await app.getByRole('button', { name: button, exact: true }).tap();
    await springboard.getByRole('dialog').getByRole('button', { name, exact: true }).tap({ timeout: 120000 });
  };
  const banner = () => springboard.getByText('The cake is ready');
  const gone = () => expect(banner()).not.toBeVisible();

  await answer('notifications', 'Allow');
  await answer('speech', 'Don’t Allow');
  await answer('location', 'Don’t Allow');

  await app.getByRole('button', { name: 'notify', exact: true }).tap();
  await banner().tap({ timeout: 3000 });
  await gone();
  for (const action of ['Later', 'Reply']) {
    await app.getByRole('button', { name: 'notify-actions' }).tap();
    await banner().longPress({ timeout: 20000 });
    await springboard.getByRole('button', { name: action }).tap();
    if (action === 'Reply') {
      await springboard.getByRole('textbox').fill('Two more minutes');
      await springboard.getByRole('button', { name: 'Send' }).tap();
    }
    await gone();
  }
"
said "event: notifications Optional(true)"
said "event: speech 1"
said "event: location authorization 2"
said "event: response com.apple.UNNotificationDefaultActionIdentifier"
said "event: response later"
said "event: response reply Two more minutes"

server=$(skyroom status --json | sed 's/.*"pid":\([0-9]*\).*/\1/')
ps -axo pid=,ppid=,comm= | awk -v server=$server '
  { parent[$1] = $2 }
  /SpringBoard.app\/SpringBoard$/ { shells[$1] }
  END { for (pid in shells) { if (parent[parent[pid]] == server) { found = 1 } } exit !found }' || { echo "FAIL SpringBoard is no fork of a template (docs/launch.md)"; exit 1; }
fi
[[ ${PART:-touches} == touches ]] || exit 0

skyroom privacy Around grant notifications
skyroom eval Around --timeout 200 "
  const banner = () => springboard.getByText('The cake is ready');
  await system.background();
  // However busy SpringBoard is while the finger is down, a tap is no long press, and a long press is one.
  const done = springboard.getByRole('button', { name: 'Done', exact: true });
  const busy = async touch => {
    await sleep(20);
    await springboard.eval(\"objc.send('NSThread', 'sleepForTimeInterval:', 0.8); await app.waitForIdle()\");
    await touch;
    await app.waitForIdle();
  };
  await busy(app.tap(200, 500, { settle: false }));
  await expect(done).not.toBeVisible();
  await busy((async () => {
    await app.tap(200, 500, { settle: false });
    await sleep(500);
    await app.longPress(200, 500, { duration: 400, settle: false });
  })());
  await expect(done).not.toBeVisible();
  await busy(app.longPress(200, 500, { duration: 1500, settle: false }));
  await done.tap();
  await expect(done).not.toBeVisible();
  await system.push({ aps: { alert: { title: 'The cake is ready' } } });
  await banner().tap({ timeout: 20000 });
  await expect(app.getByRole('button', { name: 'notify', exact: true })).toBeVisible();

  // The app gets the touch that follows at once on the one that closes an alert.
  await system.privacy('reset', 'notifications');
  const middle = async locator => {
    const { x, y, width, height } = (await locator.info()).frame;
    return [x + width / 2, y + height / 2];
  };
  const contacts = await middle(app.getByRole('button', { name: 'contacts', exact: true }));
  await app.getByRole('button', { name: 'notifications', exact: true }).tap();
  const refuse = springboard.getByRole('button', { name: 'Don’t Allow', exact: true });
  await refuse.waitFor({ timeout: 20000 });
  await app.waitForIdle();
  await app.tap(...await middle(refuse));
  await app.tap(...contacts);
  await expect(springboard.getByRole('button', { name: 'Continue' })).toBeVisible({ timeout: 20000 });
"
said "event: notifications Optional(false)"
