#!/bin/zsh -f
# check: own-server timeout=300 slow
# check: covers=src/sim/shims/app/springboard/content.m,src/sim/shims/app/tcc/ask.m,tests/apps/around/
# The question about contacts: the app sees those that the user chose, also when it starts again (docs/springboard.md).
set -e
for name in Adam Eva; do
  printf 'BEGIN:VCARD\r\nVERSION:3.0\r\nN:Novak;%s;;;\r\nFN:%s Novak\r\nEND:VCARD\r\n' $name $name
done > $TMP/two.vcf
skyroom run --detach -p $PROFILE --set springboard=on $APPS/SystemTest.app -show library
skyroom addmedia SystemTest $TMP/two.vcf
ask="await app.getByRole('button', { name: 'Contacts', exact: true }).tap()"
skyroom eval SystemTest --timeout 150 "
  const next = name => springboard.getByRole('button', { name }).tap({ timeout: 50000 });
  $ask;
  await next('Continue');
  await next('Select Contacts');
  const chosen = springboard.getByRole('button', { name: 'Continue' });
  for (let i = 0, enabled = false; i < 5 && !enabled; i++) {   // a busy SpringBoard drops a tap on a list that is new
    await springboard.getByText('Eva Novak').first().tap({ timeout: 20000 });
    enabled = await expect(chosen).toBeEnabled({ timeout: 5000 }).then(() => true, () => false);
  }
  await next('Continue');
  await next('Allow Selected Contact');
"
only_eva() {
  for i in {1..50}; do
    names=$(skyroom logs SystemTest -p $PROFILE -n 1000 | grep "event: contacts: " || true)
    [[ $names ]] && break
    sleep 0.2
  done
  [[ $names == *'contacts: ["Eva"]' ]] || { echo "FAIL the app sees other contacts than Eva: $names"; exit 1; }
}
only_eva
skyroom quit SystemTest
skyroom run --detach -p $PROFILE $APPS/SystemTest.app -show library
skyroom eval SystemTest "$ask"
only_eva

# An alert that nobody answers doesn't keep a clock that jumps from skipping waits.
skyroom privacy SystemTest reset contacts
skyroom quit SystemTest
skyroom run --detach -p $PROFILE --clock jump --set springboard=on $APPS/SystemTest.app -show library
skyroom eval SystemTest "$ask"
skyroom eval SystemTest --timeout 150 "await springboard.getByRole('button', { name: 'Continue' }).waitFor({ timeout: 50000 })"
start=$SECONDS
skyroom eval SystemTest "await sleep(60000)"
(( SECONDS - start < 50 )) || { echo "FAIL a minute beside an open alert took $(( SECONDS - start )) s"; exit 1 }

# Without it nothing is drawn, and the app is allowed at once.
skyroom run --detach -p $PROFILE-off $APPS/Around.app -do contacts
for i in {1..50}; do
  skyroom logs Around -p $PROFILE-off -n 1000 | grep -qF 'event: contacts Optional(true) 3' && break
  (( i < 50 )) || { echo "FAIL without SpringBoard the app isn't allowed at once"; exit 1; }
  sleep 0.2
done
