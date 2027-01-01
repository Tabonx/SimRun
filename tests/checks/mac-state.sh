#!/bin/zsh -f
# check: any-runtime macos
# check: covers=src/host/skyroom/state.m,src/host/skyroomd/server/state.m,src/host/skyroomd/apps/appdata.m,src/host/skyroomd/device/containers,tests/apps/mactest/Store.swift
# A macOS app goes back to data it had: files, a database, preferences, app groups and the keychain, whether it runs or not (docs/macos.md).
fail() { echo "FAIL $1"; cat $TMP/out; exit 1; }
says() { grep -qF -- "$1" $TMP/out || fail "$2 doesn't say \"$1\""; }
trap 'for app p in Kept $PROFILE $TMP/ios/Kept.app $PROFILE Kept $PROFILE-2 Kept $PROFILE-3 MacTest $PROFILE; do skyroom quit $app -p $p 2> /dev/null; done; skyroom state delete Kept $PROFILE 2> /dev/null; skyroom state delete $TMP/ios/Kept.app ios 2> /dev/null' EXIT
id=com.example.skyroom.kept
start() { skyroom run --detach --headless --mute "$@" > $TMP/out 2>&1 || fail "launch $*"; }
state() { skyroom state "$@" > $TMP/out 2>&1; }
js() { skyroom eval Kept -p $1 "$2" 2>&1; }
runs() { skyroom list | grep -q " $1 "; }
has() { js $1 "return objc.send('Store', 'kept')"; }
give() { js $1 "objc.send('Store', 'keep:', '$2')" > $TMP/out || fail "give it data"; }
all() { print "$1,$1,$1,$1,0 $1"; }   # preferences, those of a suite, a file, one of an app group, the password

# an app for macOS, and one for iOS that goes by the same name and bundle ID, as many have one. It ran here before
mkdir $TMP/mac $TMP/ios
cp -Rc $APPS/MacTest.app $TMP/mac/Kept.app && mv $TMP/mac/Kept.app/Contents/MacOS/{MacTest,Kept} && cp -Rc $APPS/Hello.app $TMP/ios/Kept.app || fail "copy the apps"
for info in $TMP/mac/Kept.app/Contents/Info.plist $TMP/ios/Kept.app/Info.plist; do
  plutil -replace CFBundleIdentifier -string $id $info && plutil -replace CFBundleName -string Kept $info || fail "name the apps"
done
plutil -replace CFBundleExecutable -string Kept $TMP/mac/Kept.app/Contents/Info.plist
codesign -s - -f --preserve-metadata=entitlements $TMP/*/Kept.app 2> /dev/null || fail "sign the apps"
start -p $PROFILE $TMP/ios/Kept.app
state save $TMP/ios/Kept.app ios -p $PROFILE || fail "save that of the app for iOS"
skyroom quit Kept -p $PROFILE
start -p $PROFILE $TMP/mac/Kept.app
give $PROFILE old
[[ $(has $PROFILE) == $(all old) ]] || fail "it hasn't the data it was given: $(has $PROFILE)"
js $PROFILE "objc.send('Store', 'fill'); objc.send('Store', 'startHelper'); await sleep(1000)" > /dev/null
home=$SKYROOM_DATA/Containers/Data/Mac/Profiles/$id/$PROFILE
mkdir $home/{Documents,tmp}/many && for ((i = 0; i < 4000; i++)); do : > $home/Documents/many/$i; : > $home/tmp/many/$i; done   # so that a copy takes a while
state save macos:$id $PROFILE || fail "save"
says "saved macos:$id's data (profile $PROFILE)" "save"
saved=$SKYROOM_DATA/States/macos:$id/$PROFILE/Container
first=$(tail -1 $saved/Documents/first) last=$(tail -1 $saved/tmp/last)
(( last > 0 && first >= last && first <= last + 1 )) || fail "the app's helper wrote on while it was saved: from $first to $last"
runs $PROFILE || fail "saving has ended the app"
state restore "" $PROFILE; (( $? == 2 )) || fail "restored the data of no app"
state delete "" $PROFILE; (( $? == 2 )) || fail "deleted a state of no app"
runs $PROFILE || fail "no app was the one that runs"
count() { tail -1 $home/tmp/last | tail -1; }   # the file grows meanwhile, and the first can give several lines
then=$(count); sleep 0.5; (( $(count) > then )) || fail "the app's helper stands still since it was saved"
[[ -s $saved/Library/Application\ Support/store.sqlite-wal ]] || fail "no write-ahead log, so this checked no database in use"
rows=$(js $PROFILE "return objc.send('Store', 'holds')")
start -p $PROFILE-2 $TMP/mac/Kept.app   # which of the two is meant makes no difference to a list
state list Kept; says " $PROFILE " "list"

# back while it runs, which ends it, and with --relaunch
give $PROFILE new
state restore Kept $PROFILE -p $PROFILE || fail "restore"
says "is as in $PROFILE again" "restore"
runs $PROFILE && fail "it still runs, with data that was taken from it"
start -p $PROFILE $TMP/mac/Kept.app
[[ $(has $PROFILE) == $(all old) ]] || fail "restored: $(has $PROFILE)"
kept=$(js $PROFILE "return objc.send('Store', 'holds')")
[[ $kept =~ '^([1-9][0-9]*),([0-9]+),ok$' && $match[1] == $match[2] && $match[1] -le ${rows%%,*} ]] || fail "the database has $kept, and when it was saved about $rows"
give $PROFILE new
skyroom state restore Kept $PROFILE -p $PROFILE --relaunch > $TMP/out 2>&1 || fail "restore --relaunch"
says "Kept is running: pid" "restore --relaunch"
start -p $PROFILE $TMP/ios/Kept.app
skyroom state restore $TMP/ios/Kept.app ios -p $PROFILE --relaunch > $TMP/out 2>&1 || fail "restore the app for iOS"
[[ $(skyroom list --json | python3 -c "import json, sys; print(*sorted(a['platform'] for a in json.load(sys.stdin)['apps'] if a['profile'] == '$PROFILE'))") == "iOS macOS" ]] || fail "not the one for iOS was relaunched: $(skyroom list)"
skyroom quit $TMP/ios/Kept.app -p $PROFILE || fail "quit the app for iOS"
[[ $(has $PROFILE) == $(all old) ]] || fail "restored and relaunched: $(has $PROFILE)"
state restore Kept $PROFILE -p $PROFILE-2 --relaunch || fail "restore into another profile"
[[ $(has $PROFILE-2) == $(all old) ]] || fail "in another profile: $(has $PROFILE-2)"
state restore $TMP/mac/Kept.app $PROFILE -p $PROFILE-3 --relaunch; (( $? == 4 )) || fail "relaunched what never ran"
says "(profile $PROFILE-3) is as in $PROFILE again, but there is no run" "restore where it never ran"
start -p $PROFILE-3 $TMP/mac/Kept.app
[[ $(has $PROFILE-3) == $(all old) ]] || fail "where it never ran: $(has $PROFILE-3)"

# what can't be
give $PROFILE new
state restore Kept nope -p $PROFILE; (( $? == 1 )) || fail "restored a state there is not"
says "has no state \"nope\"" "restore"
start -p $PROFILE $APPS/MacTest.app
state restore MacTest $PROFILE -p $PROFILE; (( $? == 1 )) || fail "restored the state of another app"
says "has no state \"$PROFILE\"" "restore another app's"
state save macos:$id more -p $PROFILE-nope; (( $? == 1 )) || fail "saved the data of a profile there is not"
says "has no data in profile $PROFILE-nope" "save"
state import $TMP/mac/Kept.app more booted && fail "import"
says "is a macOS app" "import"
runs $PROFILE && [[ $(has $PROFILE) == $(all new) ]] || fail "what was refused has changed the data: $(has $PROFILE)"

state delete Kept $PROFILE || fail "delete"
[[ ! -e $SKYROOM_DATA/States/macos:$id/$PROFILE ]] || fail "it is still there"
state restore Kept $PROFILE -p $PROFILE; (( $? == 1 )) || fail "restored a deleted state"
echo ok
