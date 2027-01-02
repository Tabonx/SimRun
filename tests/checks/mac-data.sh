#!/bin/zsh -f
# check: any-runtime macos
# check: covers=src/mac/home.m,src/mac/notify.m,src/host/skyroomd/server/mac.m,src/host/skyroomd/isolation/,src/host/skyroomd/device/containers
# check: covers=src/host/skyroomd/apps/maccopy,src/host/skyroomd/apps/appcopy,tests/apps/mactest/
# A macOS app has the data of its profile and never the user's, and it runs as it is now, however often it is rebuilt (docs/macos.md).
fail() { echo "FAIL $1"; cat $TMP/out; exit 1; }
id=com.example.skyroom.mactest app=$TMP/MacTest.app
user_home=$(dscl . -read /Users/$(id -un) NFSHomeDirectory | cut -d' ' -f2)
cp -Rc $APPS/MacTest.app $app
trap 'for p in $PROFILE $PROFILE-2 $PROFILE-3; do skyroom quit MacTest -p $p 2> /dev/null; done' EXIT
start() { skyroom run --detach --headless --mute -p $1 $app ${@:2} > $TMP/out 2>&1 || fail "launch $1"; }
probe() { skyroom eval MacTest -p $1 "return String(objc.send('Probe', $2))" > $TMP/out 2>&1; }
is() { probe $1 $2; [[ $(<$TMP/out) == $3 ]] || fail "$2 in $1 isn't $3"; }
kept() { skyroom eval MacTest -p $1 "const all = objc.send('NSUserDefaults', 'standardUserDefaults'), own = objc.send(objc.send('NSUserDefaults', 'alloc'), 'initWithSuiteName:', '$id.suite');
  return [all, own].map(d => objc.send(d, 'stringForKey:', '$2')).join()" 2>&1; }

start $PROFILE; start $PROFILE-2
data=$SKYROOM_DATA/Containers/Data/Mac/Profiles/$id
for p in $PROFILE $PROFILE-2; do
  skyroom eval MacTest -p $p "return Object.entries(objc.send('Probe', 'paths')).map(([k, v]) => k + '=' + v).join('\n')" > $TMP/out
  for folder in home HOME tmp support caches group; do
    grep -q "^$folder=.*$data/$p" $TMP/out || fail "$folder isn't in the data of $p"
  done
done

# preferences, also those of a suite, are kept and kept apart
probe $PROFILE "'set:for:', 'one', 'mine'"; probe $PROFILE-2 "'set:for:', 'two', 'mine'"
[[ $(kept $PROFILE mine) == one,one && $(kept $PROFILE-2 mine) == two,two ]] || fail "preferences of two profiles"
skyroom quit MacTest -p $PROFILE || fail "quit"
start $PROFILE
[[ $(kept $PROFILE mine) == one,one && $(kept $PROFILE last) == "written while quitting," ]] || fail "preferences after quitting: $(kept $PROFILE mine) $(kept $PROFILE last)"
probe $PROFILE "'set:for:', 'before the kill', 'mine'"
kill -9 $(skyroom list --json | python3 -c "import json, sys; print(next(a['pid'] for a in json.load(sys.stdin)['apps'] if a['profile'] == '$PROFILE'))")
while skyroom list | grep -q " $PROFILE "; do sleep 0.1; done

# relaunched as it was rebuilt
plutil -replace CFBundleShortVersionString -string 2.0 $app/Contents/Info.plist
skyroom relaunch MacTest -p $PROFILE > $TMP/out 2>&1 || fail "relaunch"
[[ $(kept $PROFILE mine) == "before the kill,before the kill" ]] || fail "preferences after a kill: $(kept $PROFILE mine)"
version="objc.send(objc.send(objc.send('NSBundle', 'mainBundle'), 'infoDictionary'), 'objectForKey:', 'CFBundleShortVersionString')"
[[ $(skyroom eval MacTest -p $PROFILE "$version") == 2.0 && $(skyroom eval MacTest -p $PROFILE-2 "$version") == 1.0 ]] || fail "not the rebuilt app"

# what is the user's, or another profile's, it can neither read nor change
for folder in $user_home/{Desktop,Documents,Pictures,Library/Preferences,Library/Containers} /Volumes; do
  is $PROFILE "'read:', '$folder'" "Operation not permitted"
done
is $PROFILE "'read:', '$data/$PROFILE-2'" "Operation not permitted"
is $PROFILE "'write:', '$user_home/.skyroom-check'" "Operation not permitted"
# also if it is told to: macOS would ask the user about their documents, not about this one
start $PROFILE-3 $user_home/Library/Preferences $TMP
is $PROFILE-3 "'read:', '$user_home/Library/Preferences'" "Operation not permitted"
is $PROFILE-3 "'read:', '$TMP'" "read"

# nor does an installed copy of the app, or another profile, hear what it tells its widgets, or it them. What is macOS's, everybody does
told=$id.$$.told everybody=com.apple.skyroom.$$.told listens=$id.$$.listens   # every process on the Mac hears them, also this check in another checkout
notifyutil -w $told -w $everybody -w $listens > $TMP/heard & listener=$!
trap 'kill $listener 2> /dev/null; for p in $PROFILE $PROFILE-2 $PROFILE-3; do skyroom quit MacTest -p $p 2> /dev/null; done' EXIT
until grep -q $listens $TMP/heard; do kill -0 $listener || fail "notifyutil"; notifyutil -p $listens > /dev/null; sleep 0.1; done
for p in $PROFILE $PROFILE-2; do probe $p "'listen:', '$told'"; probe $p "'listen:', '$everybody'"; done
notifyutil -p $told > /dev/null; probe $PROFILE "'tell:', '$told'"; probe $PROFILE "'tell:', '$everybody'"
# the last one that is told comes after whatever else would
heard() { skyroom eval MacTest -p $1 "const heard = () => objc.send('Probe', 'heard').join(); for (let i = 0; i < 200 && !heard().includes('$everybody'); i++) await sleep(50); return heard()" 2>&1; }
for i in {1..100}; do grep -q $everybody $TMP/heard && break; sleep 0.1; done
[[ $(heard $PROFILE) == $told,$everybody && $(heard $PROFILE-2) == $everybody && $(grep -v $listens $TMP/heard) == $told$'\n'$everybody ]] ||
  fail "heard $(heard $PROFILE), in another profile $(heard $PROFILE-2), outside $(<$TMP/heard)"

# nor that the user has locked the Mac: AppKit would then give XCTest the application in place of each window
lock=com.apple.sessionagent.skyroom-check-$$
notifyutil -w $lock -s $lock 1 > /dev/null & listener=$!
until [[ $(notifyutil -g $lock) == "$lock 1" ]]; do sleep 0.05; done
is $PROFILE "'state:', 'skyroom-check-$$'" 0
locked() { probe $PROFILE "'lock:', $1"; skyroom eval MacTest -p $PROFILE "await sleep(300); return objc.send('Probe', 'windowsForAccessibility')" 2>&1; }
[[ $(locked true) == AXApplication && $(locked false) == AXWindow ]] || fail "windows for XCTest on a Mac that the app believes is locked: $(locked true), unlocked: $(locked false)"

# the space that macOS would make for a file, without which apps refuse to save. It changes meanwhile
probe $PROFILE "'space'"
space=$(osascript -l JavaScript -e 'ObjC.import("Foundation"); const v = Ref();
  $.NSURL.fileURLWithPath("/Users").getResourceValueForKeyError(v, $.NSURLVolumeAvailableCapacityForImportantUsageKey, null); v[0].js')
(( space > 0 && $(<$TMP/out) > space * 0.8 && $(<$TMP/out) < space * 1.2 )) || fail "the free space isn't about $space"

# what services of macOS would keep in the user's home
cp /System/Library/Fonts/Supplemental/Arial.ttf $TMP/font.ttf
is $PROFILE "'registerFont:', '$TMP/font.ttf'" "registered true, as the app's true"
background="objc.send('NSURLSessionConfiguration', 'backgroundSessionConfigurationWithIdentifier:', 'mactest')"
[[ $(skyroom eval MacTest -p $PROFILE "return String(objc.send($background, 'identifier'))") == null ]] || fail "macOS would load files for it"
is $PROFILE "'write:', '$data/$PROFILE/Documents/mine'" written
# AppKit asks about a document without earlier versions, in an alert that waits for an answer. OK keeps NO, as in profiles from before
probe $PROFILE "'set:for:', 'NO', 'NSDocumentSuppressTempVersionStoreWarning'"
skyroom eval MacTest -p $PROFILE --timeout 10 "objc.send('Probe', 'closeEdited:', '$data/$PROFILE/Documents/mine'); while (!objc.send('Probe', 'closes')) await sleep(50)" > $TMP/out 2>&1 ||
  fail "closing an edited document"
[[ $(<$data/$PROFILE/Documents/mine) == "a note" ]] || fail "the closed document"
probe $PROFILE "'start:with:', '/usr/bin/defaults', ['write', '$id.child', 'a', 'b']"
# find exits 1 for the folders that macOS keeps from this check
[[ -z $(find $user_home/Library -maxdepth 3 -name "*skyroom.mactest*" 2> /dev/null) ]] || fail "left something in the user's Library"
for domain in $id $id.suite $id.child; do defaults read $domain > $TMP/out 2>&1 && fail "wrote the user's preferences of $domain"; done

# its profiles
skyroom profiles MacTest > $TMP/out 2>&1; grep -q $PROFILE-2 $TMP/out || fail "profiles"
skyroom quit MacTest -p $PROFILE-2
skyroom profiles delete MacTest $PROFILE-2 > $TMP/out 2>&1 || fail "profiles delete"
[[ ! -e $data/$PROFILE-2 && -e $data/$PROFILE ]] || fail "deleted another profile"
start $PROFILE-2
[[ $(kept $PROFILE-2 mine) == "," ]] || fail "a new profile has a deleted one's preferences"
echo ok
