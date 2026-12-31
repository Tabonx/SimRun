#!/bin/zsh -f
# check: covers=src/mac/entitlements.m,src/mac/icloud.m,src/host/skyroomd/apps/maccopy,src/host/skyroomd/isolation/,tests/apps/mactest/
# A macOS app that keeps its library in iCloud: it finds the entitlements of its own signature, iCloud is signed out, and nothing gets
# to the user's account (docs/macos.md). The answers are those of a Simulator on iOS 27.3 that is signed out, for the same code.
fail() { echo "FAIL $1"; cat $TMP/out; exit 1; }
trap 'for p in $PROFILE $PROFILE-2 $PROFILE-none; do skyroom quit MacTest -p $p 2> /dev/null; done' EXIT
start() { skyroom run --detach --headless --mute -p $1 ${2:-$APPS/MacTest.app} > $TMP/out 2>&1 || fail "launch $1"; }
is() {   # <profile> <class> <message and arguments> <pattern of the answer>
  skyroom eval MacTest -p $1 "return String(objc.send('$2', $3))" > $TMP/out 2>&1
  [[ $(<$TMP/out) == $~4 ]] || fail "$3 in $1 isn't $4"
}
answers() {   # <profile> <question=answer>...
  local profile=$1 q
  shift
  for q in "$@"; do
    skyroom eval MacTest -p $profile "for (let i = 0; i < 400 && objc.send('Cloud', 'answer:', '${q%%=*}') == 'none yet'; i++) await sleep(50);
      return String(objc.send('Cloud', 'answer:', '${q%%=*}'))" > $TMP/out 2>&1
    [[ $(<$TMP/out) == ${q#*=} ]] || fail "${q%%=*} in $profile isn't ${q#*=}"
  done
}

start $PROFILE
[[ $(<$TMP/out) == *"signature: keychain-access-groups"* ]] || fail "run names other entitlements as missing"
is $PROFILE Cloud "'entitlement:', 'com.apple.developer.icloud-container-environment'" Development
is $PROFILE Cloud "'entitlement:', 'com.apple.security.application-groups'" "*group.com.example.skyroom.mactest*"
is $PROFILE Cloud "'entitlement:', 'com.apple.developer.no-such-thing'" nil
is $PROFILE Cloud "'entitlementOfHelper:', 'com.apple.security.application-groups'" nil
is $PROFILE Cloud "'signature'" "com.example.skyroom.mactest: *com.apple.developer.icloud-container-identifiers*keychain-access-groups"

is $PROFILE Cloud "'identityToken'" "nil, folder nil"
for question in askCloudKit syncEngine openStore registerForPush; do is $PROFILE Cloud "'$question'" "*"; done
signed_out="CKErrorDomain 9"
answers $PROFILE account=3 {user,permission,share}=$signed_out {fetch,save,query,zone,changes,zoneChanges,subscribe,operation}=$signed_out \
  engine{Fetch,Send}=$signed_out store=1 "mirror=NSCocoaErrorDomain 134400"
# the Simulator reads the public database from Apple's server
answers $PROFILE "public=CKErrorDomain 6"
is $PROFILE Cloud "'keyValue:', 'one'" one
is $PROFILE Cloud "'keyValueOfTypes'" "true 3 0.5"
# the services that have the user's account, and one that the app may reach, or this would check nothing
is $PROFILE Probe "'reaches:', 'com.apple.fonts'" true
for service in cloudd bird kvsd apsd accountsd.accountmanager ak.auth.xpc securityd.xpc identityservicesd.desktop.auth; do
  is $PROFILE Probe "'reaches:', 'com.apple.$service'" false
done
is $PROFILE Cloud "'answer:', 'push'" "none yet"

# kept in the profile, and only there
skyroom quit MacTest -p $PROFILE > $TMP/out 2>&1 || fail quit
start $PROFILE; start $PROFILE-2
is $PROFILE Cloud "'keyValue:', null" one
is $PROFILE-2 Cloud "'keyValue:', null" nil
for p in $PROFILE $PROFILE-2; do is $p Cloud "'openStore'" "*"; done
answers $PROFILE store=2
answers $PROFILE-2 store=1

# an app without entitlements has none here either
cp -Rc $APPS/MacTest.app $TMP/MacTest.app
codesign --force --sign - $TMP/MacTest.app 2> $TMP/out || fail "sign it again"
start $PROFILE-none $TMP/MacTest.app
is $PROFILE-none Cloud "'entitlement:', 'com.apple.developer.icloud-container-environment'" nil
is $PROFILE-none Cloud "'signature'" "com.example.skyroom.mactest: "
echo ok
