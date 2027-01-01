#!/bin/zsh -f
# check: any-runtime macos
# check: covers=src/mac/hide.m,src/mac/status.m,src/mac/leave.m,src/mac/input.m,src/mac/drag.m,src/mac/focus.m,src/mac/pasteboard.m,src/mac/web.m,src/mac/mac,src/host/skyroomd/server/mac.m,src/host/skyroomd/isolation/,src/host/simbox/
# check: covers=src/host/skyroomd/device/containers,tests/mac/,tests/apps/mactest/
# Whatever a macOS app does, a user sees none of its windows, it isn't in front or in the Dock, and their keyboard, mouse and pasteboard stay theirs (docs/macos.md).
fail() { echo "FAIL $1"; cat $TMP/watched $TMP/out; exit 1; }
app=$APPS/MacTest.app
user_home=$(dscl . -read /Users/$(id -un) NFSHomeDirectory | cut -d' ' -f2)
probe() { skyroom eval MacTest -p $PROFILE "return String(objc.send('Probe', $1))" > $TMP/out 2>&1; }
is() { probe $1; [[ $(<$TMP/out) == ${~2} ]] || fail "$1 isn't $2"; }
# how often an app had the trackpad click
clicks() { hidutil dump system | grep -c "<string>AppKitActuateWithID<"; }
logged() {
  for i in {1..100}; do skyroom logs MacTest -p $PROFILE > $TMP/out; grep -q -- "$1" $TMP/out && return; sleep 0.1; done
  fail "the log doesn't say \"$1\""
}

# for the app to open, as a link or a document opens one that LaunchServices knows
register=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
mkdir -p $TMP/Other.app/Contents/MacOS
print '#include <stdio.h>\nint main(void) { fclose(fopen(OPENED, "w")); }' > $TMP/other.c
xcrun --sdk macosx clang -DOPENED="\"$TMP/opened\"" $TMP/other.c -o $TMP/Other.app/Contents/MacOS/Other || fail "compile the other app"
plutil -create xml1 $TMP/Other.app/Contents/Info.plist
plutil -insert CFBundleExecutable -string Other $TMP/Other.app/Contents/Info.plist
plutil -insert CFBundleIdentifier -string com.example.skyroom.other $TMP/Other.app/Contents/Info.plist
plutil -insert LSUIElement -bool true $TMP/Other.app/Contents/Info.plist
$register -f $TMP/Other.app

# for the app to bring to the front
mkdir -p $TMP/Front.app/Contents/MacOS
print '#import <AppKit/AppKit.h>\nint main(void) { [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyAccessory]; [NSApp run]; }' > $TMP/front.m
xcrun --sdk macosx clang $TMP/front.m -framework AppKit -o $TMP/Front.app/Contents/MacOS/Front || fail "compile the app for the front"
sed 's/Other/Front/; s/skyroom.other/skyroom.front/' $TMP/Other.app/Contents/Info.plist > $TMP/Front.app/Contents/Info.plist
$TMP/Front.app/Contents/MacOS/Front & front=$!

$TESTS/macwatch $SKYROOM_DATA/Containers/Data/Mac/Profiles/com.example.skyroom.mactest/$PROFILE $TMP/watched $front & watcher=$!
trap 'kill $watcher $front 2> /dev/null; $register -u $TMP/Other.app; skyroom quit MacTest -p $PROFILE 2> /dev/null' EXIT
until grep -q watching $TMP/watched 2> /dev/null; do kill -0 $watcher || fail "macwatch"; sleep 0.1; done
key=$(sed -n 's/^watching //p' $TMP/watched)

MACTEST_EARLY=1 skyroom run --detach --headless --mute -p $PROFILE $app > $TMP/out 2>&1 || fail "launch"
is "'windows'" "visible 1, key 1, active true"
is "'bareWindow'" "on 0 spaces of displays"
is "'takeDisplay'" "captured false, warped false, listens false"
probe "'everything'"; probe "'dragWindow'"; probe "'fullScreen'"; probe "'menuBar:', true"; probe "'sheet'"; probe "'openPanel'"
logged "modal open panel: 0"
skyroom eval MacTest -p $PROFILE "await app.waitForIdle(); await sleep(2000)" > /dev/null
probe "'reopenSheet'"
probe "'menu'"
skyroom eval MacTest -p $PROFILE "await sleep(500)" > /dev/null
clicked=$(clicks)
is "'eavesdrop'" "helper false, mask 0, touches false, keyboards false, settings false, services 0, cursor false"
skyroom eval MacTest -p $PROFILE "await sleep(1500)" > /dev/null
[[ $(clicks) == $clicked ]] || fail "the trackpad clicked under the user's finger"
is "'windows'" "visible <6->, key 1, active true"

is "'pressForTheUser'" false
probe "'drag'"; logged "dragged: 0"
probe "'bringForward:', $front"

# what others would show for it
is "'launch:', '$TMP/Other.app'" false; logged "opened: false"
is "'tellFinder'" "-*"
is "'showInFinder'" true; logged "asked Finder to show /bin/ls, /bin/sh"; logged "asked Finder to show /bin/cat"; logged "asked Finder to show /bin$"
probe "'askToFilm'"; logged "camera: false"
probe "'askToNotify'"; logged "notifications: false"
probe "'askForTheRest'"; logged "calendars: false"; logged "reminders: false"
is "'reaches:', 'com.apple.distributed_notifications@Uv3'" false
probe "'tellOtherApps'"
is "'authentication'" "password false, biometry false"
is "'shortcut:', $key" 0; sleep 0.5

# sound and the microphone, for which coreaudiod would ask: only whether it could be asked
for service in audio.audiohald audio.coreaudiod audio.AudioSession audio.SystemSoundServer-OSX speech.speechsynthesisd.arm64 tccd; do
  is "'reaches:', 'com.apple.$service'" false
done
python3 -c "import wave; w = wave.open('$TMP/silence.wav', 'wb'); w.setnchannels(1); w.setsampwidth(2); w.setframerate(8000); w.writeframes(bytes(160000))"
skyroom eval MacTest -p $PROFILE "const configuration = objc.send(objc.send('WKWebViewConfiguration', 'alloc'), 'init');
  objc.send(configuration, 'setMediaTypesRequiringUserActionForPlayback:', 0);
  const web = objc.send(objc.send('WKWebView', 'alloc'), 'initWithFrame:configuration:', { x: 0, y: 0, width: 200, height: 100 }, configuration), preferences = objc.send(objc.send(web, 'configuration'), 'preferences');
  const window = objc.send(objc.send(objc.send('NSApplication', 'sharedApplication'), 'windows'), 'firstObject');
  objc.send(objc.send(window, 'contentView'), 'addSubview:', web);
  const sound = objc.send(objc.send('NSData', 'dataWithContentsOfFile:', '$TMP/silence.wav'), 'base64EncodedStringWithOptions:', 0);
  const page = n => '<title>page</title><audio id=a autoplay loop src=\"data:audio/wav;base64,' + sound + '\"></audio><script>setTimeout(() => document.title = ' + n + ', 100);'
    + 'setInterval(() => { if (a.currentTime) document.title = \"plays\" }, 100)</script>';
  for (const n of [1, 2]) {   // also after another page
    objc.send(web, 'loadHTMLString:baseURL:', page(n), null);
    while (objc.send(web, 'title') != n) await sleep(50);
    objc.send(web, 'evaluateJavaScript:completionHandler:', 'a.play().catch(() => {}); 1', null);   // as if the user had clicked
    await sleep(1000);
  }
  objc.send(web, 'removeFromSuperview');
  return [objc.send(web, 'title'), objc.send(web, '_mediaMutedState'), Number(objc.send(preferences, '_mediaDevicesEnabled'))].join()" > $TMP/out 2>&1
[[ $(<$TMP/out) == 2,1,0 ]] || fail "a web view plays or records"
is "'play:', '/System/Library/Sounds/Ping.aiff'" "engine false, *"

# a pasteboard of its own, and one of each run
is "'reaches:', 'com.apple.pasteboard.1'" false
is "'pasted'" nothing
probe "'copy:', 'text of the app'"
is "'pasted'" "text of the app"
skyroom run --detach --headless --mute -p $PROFILE-2 $app > /dev/null || fail "launch another"
[[ $(skyroom eval MacTest -p $PROFILE-2 "return String(objc.send('Probe', 'pasted'))") == nothing ]] || fail "two runs share a pasteboard"
[[ $(skyroom eval MacTest -p $PROFILE-2 "return String(objc.send('Probe', 'windows'))") == "visible 1, key 1, active true" ]] || fail "the SwiftUI window"
other=$(skyroom list --json | python3 -c "import json, sys; print(next(a['pid'] for a in json.load(sys.stdin)['apps'] if a['profile'] == '$PROFILE-2'))")
is "'kill:', $other" "terminated false, killed false"
# what a script does with the mouse, the keyboard and menus, also what a user would see
skyroom eval MacTest -p $PROFILE-2 --video $TMP/film.mp4 "const get = (role, name) => app.getByRole(role, { name });
  const fails = async locator => { if (await locator.tap().then(() => true, () => false)) throw new Error(locator + ' works'); };
  objc.send('Probe', 'openWindow:', 'input'); await app.waitForIdle();
  await get('image', 'Canvas').click({ button: 'right' });
  await get('textbox', 'Text').fill('typed'); await app.press('Meta+a'); await app.press('Meta+c');
  await get('link', 'Terms').tap();
  objc.send('Probe', 'openWindow:', 'lists'); await app.waitForIdle();
  await app.getByText('Parcel').dragTo(app.getByText('Shelf')); await expect(app.getByTestId('lists.did')).toHaveText('parcel 16 inside');
  objc.send('Probe', 'menuBar:', true); await app.waitForIdle();
  await get('button', 'Mail').tap(); await app.press('Escape'); await get('button', 'Disk').tap(); await get('button', 'MACTEST').tap();
  for (const name of ['Hide Others', 'Start Dictation…', 'Emoji & Symbols', 'Minimize']) await fails(get('menuitem', name));
  const nsapp = objc.send('NSApplication', 'sharedApplication');
  objc.send(nsapp, 'orderFrontColorPanel:', null); await app.waitForIdle();
  await fails(get('switch', 'pick color'));
  objc.send(objc.send('NSFontManager', 'sharedFontManager'), 'orderFrontFontPanel:', null); await sleep(1000)" > $TMP/out 2>&1 || fail "what a script does"
[[ -s $TMP/film.mp4 ]] || fail "a film of it"
[[ $(skyroom eval MacTest -p $PROFILE-2 "return String(objc.send('Probe', 'pasted'))") == typed ]] || fail "copying"
skyroom quit MacTest -p $PROFILE-2 || fail "quit another"

# Without its library an app can't make a window, and has the user's data as little: here as a program that the app starts, which
# macOS has lose the variable that inserts the library. With the library but no pass it ends.
executable=$(skyroom list --json | python3 -c "import json, sys; print(next(a['executable'] for a in json.load(sys.stdin)['apps'] if a['profile'] == '$PROFILE'))")
alone="const run = objc.send('Probe', 'start:with:', '/usr/bin/env', ['MACTEST_ALONE=1', ...more, '$executable']); return String(run)"
skyroom eval MacTest -p $PROFILE "const more = []; $alone" > $TMP/out 2>&1
logged "alone: connection 0, window error 1000, pasted nothing"
library=$ROOT/build/SkyRoom.app/Contents/Resources/lib/mac.dylib
skyroom eval MacTest -p $PROFILE "const more = ['SKYROOM_PASS=forged', 'DYLD_INSERT_LIBRARIES=$library']; $alone" > $TMP/out 2>&1
grep -qx "exit 1" $TMP/out || fail "started without a pass"
logged "can't connect to the window server from its sandbox"

skyroom quit MacTest -p $PROFILE || fail "quit"
kill $watcher; wait $watcher
samples=$(sed -n 's/^samples=\([0-9]*\) .*/\1/p' $TMP/watched) windows=$(sed -n 's/.* windows=//p' $TMP/watched)
(( samples > 100 && windows >= 6 )) || fail "the watcher saw too little"
[[ $(grep -c . $TMP/watched) == 2 ]] || fail "a user would have noticed the app"
[[ -z $(find $user_home/Library -maxdepth 3 -name "com.example.skyroom.mactest*" 2> /dev/null) ]] || fail "a service of macOS kept something for the app"
[[ ! -e $TMP/opened ]] || fail "it opened another app"
echo "$samples samples, $windows windows"
