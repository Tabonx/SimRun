#!/bin/zsh -f
# check: any-runtime macos slow timeout=180
# check: covers=src/mac/leave.m,src/mac/input.m,src/mac/hide.m,tests/mac/userdrag
# While a script uses a macOS app, a window that the user drags stays with their pointer (docs/macos.md). It takes the real pointer.
[[ -n $MOUSE ]] || { echo "it takes the mouse: MOUSE=1, on a Mac that nobody uses"; exit 77; }
fail() { echo "FAIL $1"; cat $TMP/script $TMP/drags 2> /dev/null; exit 1; }
trap 'skyroom quit MacTest -p $PROFILE 2> /dev/null' EXIT
skyroom run --detach --headless --mute -p $PROFILE $APPS/MacTest.app > /dev/null || fail "launch"
lockf -k /tmp/skyroom-user-drag.lock $TESTS/userdrag 2 > $TMP/drags
case $? in
  0) ;;
  77) echo "macOS doesn't let $TESTS/userdrag press the mouse"; exit 77 ;;
  *) fail "something else stops the drags" ;;
esac
print > $TMP/go
while [[ -e $TMP/go ]]; do
  skyroom eval MacTest -p $PROFILE "objc.send('Probe', 'openWindow:', 'input'); await app.waitForIdle();
    const text = app.getByRole('textbox', { name: 'Text' });
    for (let i = 0; i < 5; i++) { await text.tap(); await text.hover(); await text.fill('typed'); }
    await app.getByRole('image', { name: 'Canvas' }).click({ button: 'right' });
    objc.send('Probe', 'openWindow:', 'lists'); await app.waitForIdle();
    await app.getByText('Parcel', { exact: true }).dragTo(app.getByText('Shelf'))" > $TMP/script 2>&1 || break
  print 1 >> $TMP/rounds
done &
script=$!
lockf -k /tmp/skyroom-user-drag.lock $TESTS/userdrag 15 > $TMP/drags || fail "a script stops the user's drag"
kill -0 $script 2> /dev/null || fail "the script"
mv $TMP/go $TMP/done
wait $script
[[ -s $TMP/rounds ]] || fail "the script did nothing meanwhile"
echo "$(tail -1 $TMP/drags), $(grep -c . $TMP/rounds) rounds of the script"
