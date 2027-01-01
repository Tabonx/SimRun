#!/bin/zsh -f
# check: own-server timeout=240 any-runtime macos
# check: covers=src/mac/settings.m,src/host/skyroom/capture/,src/host/skyroom/set.m,src/host/skyroomd/server/state.m,src/host/skyroomd/server/mac.m,src/script/js/playwright.js,tests/apps/mactest/
# The appearance of a macOS app, from its launch on and while it runs, and skyroom capture in sizes of its window, with the data of a profile.
fail() { echo "FAIL $1"; cat $TMP/out; exit 1; }
says() { grep -qF -- "$1" $TMP/out || fail "it doesn't say \"$1\""; }
start() { skyroom run --detach --headless --mute "$@" $app > $TMP/out 2>&1; }
capture() { skyroom capture "$@" > $TMP/out 2>&1; }
script() { skyroom eval MacTest -p looks "$@" > $TMP/out 2>&1 || fail "a script"; }
looks() {
  script "return String(objc.send(objc.send(objc.send('NSApplication', 'sharedApplication'), 'effectiveAppearance'), 'name'))"
  says NSAppearanceName$1
}
app=$APPS/MacTest.app
cd $TMP

start -p looks --set appearance=blue; (( $? == 7 )) || fail "status for no appearance"
says "appearance can't be blue; it is light, dark or default"
start -p looks --set text-size=large && fail "launched with a setting of iOS"
says "no setting text-size in a macOS app"
for first second in light dark dark light; do
  start -p looks --set appearance=$first --wait-for Note || fail "launch"
  looks ${${first/light/Aqua}/dark/DarkAqua}
  skyroom set MacTest -p looks appearance=$second > $TMP/out 2>&1 || fail "set"
  looks ${${second/light/Aqua}/dark/DarkAqua}
  skyroom relaunch MacTest -p looks > $TMP/out 2>&1 || fail "relaunch"
  looks ${${first/light/Aqua}/dark/DarkAqua}
  skyroom quit MacTest -p looks
done
start -p looks --set appearance=dark || fail "launch"
script "await app.emulateMedia({ colorScheme: 'light' }); return app.settings()"; says '"light"'
# no other app hears of it, which would have the open menu of this one lose its highlight
start -p other || fail "launch another"
in_other() { skyroom eval MacTest -p other "const report = app.getByText('Report', { exact: true }); $1" > $TMP/out 2>&1 || fail "a menu of another app"; }
in_other "objc.send('Probe', 'openWindow:', 'input'); await app.waitForIdle(); await report.click({ button: 'right' }); await app.press('ArrowDown')"
for look in dark light; do skyroom set MacTest -p looks appearance=$look > $TMP/out 2>&1 || fail "set"; done
in_other "await app.press('Enter'); await expect(app.getByTestId('did')).toHaveText('renamed')"
skyroom quit MacTest -p other
# an app with an appearance of its own keeps it
script "objc.send('Probe', 'appearance:', 'dark'); await app.waitForIdle()"; looks DarkAqua
script "await app.emulateMedia({ colorScheme: null }); return app.settings()"; [[ $(<$TMP/out) == "{}" ]] || fail "back to the Mac's"
script "await app.getByRole('textbox').first().fill('kept')"
script "return objc.send(objc.send('NSScreen', 'mainScreen'), 'frame').width"
display=$(<$TMP/out)x500
skyroom quit MacTest -p looks

cat > states.js <<'JS'
({
  first: { waitFor: 'Note' },
  settings: { run: async () => { await app.press('Meta+,') } },
})
JS
sizes=(--size 700x400 --size 900x600 --set appearance=light,dark)
capture -o one -f states.js -p looks $sizes $app || fail "capture"
for state in first settings; do
  grep -q 'value="kept"' one/$state-900x600-dark.txt || fail "the data of the profile"
done
grep -q 'window "General" (key' one/settings-700x400-light.txt && grep -q '(700x400 at 0,0)' one/settings-700x400-light.txt || fail "the windows"
scale=$(( $(sips -g pixelWidth one/first-700x400-dark.png | sed -n 's/.*: //p') / 700 ))
sips -g pixelWidth -g pixelHeight one/first-900x600-light.png > out; grep -q "pixelWidth: $((900 * scale))" out && grep -q "pixelHeight: $((600 * scale))" out || fail "the size of a picture"
skyroom diff one/first-700x400-light.png one/first-700x400-dark.png > /dev/null && fail "light looks like dark"
capture -o two -f states.js -p looks $sizes --against one $app || fail "differs from itself"
capture -o three -f states.js --only first $sizes --against one $app && fail "status for other data"
says '- textbox "Note" value="kept"'
# no part of a window is left out as the status bar and the home indicator of a device are, and a window moves to stay on the display
cat > titles.js <<'JS'
const front = () => objc.send(objc.send(objc.send('NSApplication', 'sharedApplication'), 'orderedWindows'), 'firstObject');
({
  before: { waitFor: 'Note' },
  after: { waitFor: 'Note', run: async () => { objc.send(front(), 'setTitle:', 'Other') } },
})
JS
capture -o titles -f titles.js --size 900x700 --set appearance=light $app || fail "titles"
skyroom diff titles/before.png titles/after.png > out; grep -q "changed in 1" out || fail "left out the title bar"
capture -o edge --size $display $app/Contents/MacOS/MacTest || fail "the width of the display"
capture -o wide --size 9000x500 $app && fail "a window larger than the display"
says "not 9000x500"
capture -o small --size 10x10 $app && fail "a size that the app doesn't take"
says "not 10x10"
for wrong in "--size 10" "--icons" "-d iPhone-Air"; do
  capture -o wrong ${=wrong} $app; (( $? == 2 )) || fail "status for $wrong"
done
capture -o wrong --size 800x600 $APPS/Hello.app; (( $? == 2 )) || fail "status for the size of an iOS app"
[[ ! -e wrong ]] || fail "wrote something"
[[ $(skyroom profiles MacTest) != *capture-* ]] || fail "left profiles"
echo ok
