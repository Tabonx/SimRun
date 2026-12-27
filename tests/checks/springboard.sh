#!/bin/zsh -f
# check: own-server timeout=400
# The runtime's SpringBoard and daemons ask for permissions and show banners (docs/springboard.md).
set -e
simrun run --detach -p $PROFILE --set springboard=on $APPS/Around.app
said() {
  for i in {1..50}; do
    simrun logs Around -p $PROFILE -n 1000 | grep -qF -- "$1" && return
    sleep 0.2
  done
  echo "FAIL the app didn't say: $1"
  simrun logs Around -p $PROFILE -n 1000 | grep "event:"
  exit 1
}

simrun eval Around "expect(springboard.getByText('Nothing')).toBeVisible({ timeout: 100 })
return 1" && { echo "FAIL an assertion on SpringBoard that isn't awaited passes"; exit 1 }

simrun eval Around --timeout 200000 "
  const answer = async (button, name) => {
    await app.getByRole('button', { name: button, exact: true }).tap();
    await springboard.getByRole('button', { name, exact: true }).tap({ timeout: 120000 });
  };
  const banner = () => springboard.getByText('The cake is ready');
  const gone = () => expect(banner()).not.toBeVisible();

  await answer('notifications', 'Allow');
  await answer('speech', 'Don’t Allow');
  await answer('location', 'Don’t Allow');

  await app.getByRole('button', { name: 'notify', exact: true }).tap();
  await banner().tap({ timeout: 5000 });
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
  await busy(app.longPress(200, 500, { duration: 1500, settle: false }));
  await done.tap();
  await expect(done).not.toBeVisible();
  await system.push({ aps: { alert: { title: 'The cake is ready' } } });
  await banner().tap({ timeout: 20000 });
  await expect(app.getByRole('button', { name: 'notify', exact: true })).toBeVisible();

  // The app gets the touch that follows at once on the one that closes an alert.
  await system.privacy('reset', 'notifications');
  await system.privacy('reset', 'location');
  const middle = async locator => {
    const { x, y, width, height } = (await locator.info()).frame;
    return [x + width / 2, y + height / 2];
  };
  const location = await middle(app.getByRole('button', { name: 'location', exact: true }));
  await app.getByRole('button', { name: 'notifications', exact: true }).tap();
  const refuse = springboard.getByRole('button', { name: 'Don’t Allow', exact: true });
  await refuse.waitFor({ timeout: 20000 });
  await app.waitForIdle();
  await app.tap(...await middle(refuse));
  await app.tap(...location);
  await expect(springboard.getByRole('button', { name: 'Allow Once' })).toBeVisible({ timeout: 20000 });
"
said "event: notifications Optional(true)"
said "event: speech 1"
said "event: location authorization 2"
said "event: response com.apple.UNNotificationDefaultActionIdentifier"
said "event: response later"
said "event: response reply Two more minutes"
said "event: notifications Optional(false)"

server=$(simrun status --json | sed 's/.*"pid":\([0-9]*\).*/\1/')
ps -axo pid=,ppid=,comm= | awk -v server=$server '
  { parent[$1] = $2 }
  /SpringBoard.app\/SpringBoard$/ { shells[$1] }
  END { for (pid in shells) { if (parent[parent[pid]] == server) { found = 1 } } exit !found }' || { echo "FAIL SpringBoard is no fork of a template (docs/launch.md)"; exit 1; }

# locationd asks nothing else before it has an answer, so its question comes again.
simrun quit Around
# Over an app in an endless animation, in which it gets no touch itself, SpringBoard gets its own.
simrun run --detach -p $PROFILE --set springboard=on $APPS/Around.app -pulse
simrun eval Around --timeout 100000 "
  await springboard.getByRole('button', { name: 'Allow While Using App' }).waitFor({ timeout: 50000 });
  const covered = await app.getByRole('button', { name: 'speech' }).tap({ timeout: 300 }).catch(e => String(e));
  if (!/covered by what iOS shows/.test(covered)) { throw new Error('a tap below an alert says: ' + covered); }
  await springboard.getByRole('button', { name: 'Allow While Using App' }).tap({ timeout: 50000 });
  await expect(springboard.getByRole('button', { name: 'Allow While Using App' })).not.toBeVisible();
  for (const touch of [() => app.tap(200, 300), () => app.tap(80, 5), () => app.swipe(80, 5, 300, 5)]) {
    const blocked = await touch().catch(e => String(e));
    if (!/UIKit drops a touch/.test(blocked)) { throw new Error(touch + ' on an animated view says: ' + blocked); }
  }
  await app.swipe(80, 5, 80, 600);
  await expect(springboard.getByText(/^[A-Z][a-z]+day\\b/)).toBeVisible();"
said "event: location authorization 4"

# Without it nothing is drawn, and the app is allowed at once.
simrun quit Around
simrun run --detach -p $PROFILE $APPS/Around.app -do contacts
said "event: contacts Optional(true) 3"

# The rest of the question about contacts: the app sees those that the user chose, also when it starts again.
simrun quit Around
for name in Adam Eva; do
  printf 'BEGIN:VCARD\r\nVERSION:3.0\r\nN:Novak;%s;;;\r\nFN:%s Novak\r\nEND:VCARD\r\n' $name $name
done > $TMP/two.vcf
simrun run --detach -p $PROFILE --set springboard=on $APPS/SystemTest.app -show library
simrun addmedia SystemTest $TMP/two.vcf
ask="await app.getByRole('button', { name: 'Contacts', exact: true }).tap()"
simrun eval SystemTest --timeout 150000 "
  const next = name => springboard.getByRole('button', { name }).tap({ timeout: 50000 });
  $ask;
  await next('Continue');
  await next('Select Contacts');
  await springboard.getByText('Eva Novak').first().tap({ timeout: 20000 });
  await next('Continue');
  await next('Allow Selected Contact');
"
only_eva() {
  for i in {1..50}; do
    names=$(simrun logs SystemTest -p $PROFILE -n 1000 | grep "event: contacts: " || true)
    [[ $names ]] && break
    sleep 0.2
  done
  [[ $names == *'contacts: ["Eva"]' ]] || { echo "FAIL the app sees other contacts than Eva: $names"; exit 1; }
}
only_eva
simrun quit SystemTest
simrun run --detach -p $PROFILE $APPS/SystemTest.app -show library
simrun eval SystemTest "$ask"
only_eva

# An alert that nobody answers doesn't keep a clock that jumps from skipping waits.
simrun privacy SystemTest reset contacts
simrun quit SystemTest
simrun run --detach -p $PROFILE --clock jump --set springboard=on $APPS/SystemTest.app -show library
simrun eval SystemTest "$ask"
simrun eval SystemTest --timeout 150000 "await springboard.getByRole('button', { name: 'Continue' }).waitFor({ timeout: 50000 })"
start=$SECONDS
simrun eval SystemTest "await sleep(60000)"
(( SECONDS - start < 15 )) || { echo "FAIL a minute beside an open alert took $(( SECONDS - start )) s"; exit 1 }
