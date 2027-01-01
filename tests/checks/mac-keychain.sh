#!/bin/zsh -f
# check: any-runtime macos
# check: covers=src/keychain/,include/keychain.h,src/mac/mac.m,tests/apps/mactest/
# A macOS app has both keychains of macOS in its profile, and never the user's (docs/keychain.md).
fail() { echo "FAIL $1"; cat $TMP/out; exit 1; }
trap 'for p in $PROFILE $PROFILE-2; do skyroom quit MacTest -p $p 2> /dev/null; done' EXIT
start() { skyroom run --detach --headless --mute -p $1 $APPS/MacTest.app > $TMP/out 2>&1 || fail "launch $1"; }
is() {   # <profile> <message and arguments, with the queries any, old (file-based) and new (data protection)> <answer>
  skyroom eval MacTest -p $1 "const any = { class: 'genp', svce: 'mactest', acct: 'me' }, old = { ...any, nleg: false }, new_ = { ...any, nleg: true };
    const all = { m_Limit: 'm_LimitAll' }, value = text => ({ v_Data: text });
    return String(objc.send('Keychain', $2))" > $TMP/out 2>&1
  [[ $(<$TMP/out) == $3 ]] || fail "$2 in $1 isn't $3"
}
missing=-25300 duplicate=-25299

start $PROFILE; start $PROFILE-2
is $PROFILE "'ofTheUser'" "added false, found false, -25307"

# an app that moves a password from the old keychain to the new one, as macOS has it
is $PROFILE "'find:', any" $missing
is $PROFILE "'add:', { ...any, ...value('one') }" 0
is $PROFILE "'add:', { ...any, ...value('two') }" $duplicate
is $PROFILE "'find:', new_" $missing
is $PROFILE "'find:', { ...old, agrp: 'a group' }" "0 one"
is $PROFILE "'add:', { ...new_, ...value('two') }" 0
is $PROFILE "'find:', any" "0 two"
is $PROFILE "'find:', { ...any, ...all }" "0 two one"
is $PROFILE "'update:to:', old, { agrp: 'a group', ...value('three') }" 0
is $PROFILE "'find:', old" "0 three"
is $PROFILE "'delete:', old" 0
is $PROFILE "'find:', any" "0 two"
is $PROFILE "'find:', { ...new_, agrp: 'ABCDE12345.com.example.skyroom.mactest' }" "0 two"
is $PROFILE "'add:', { ...any, sync: true, ...value('synced') }" 0
is $PROFILE "'find:', { ...old, sync: true }" $missing
is $PROFILE "'find:', { ...new_, sync: true }" "0 synced"
is $PROFILE "'find:', { ...any, r_Data: false, r_Ref: true }" "-4"
is $PROFILE "'add:', { ...any, acct: 'moves', ...value('moves') }" 0
is $PROFILE "'update:to:', { ...any, acct: 'moves' }, { sync: true }" 0
is $PROFILE "'find:', { ...old, acct: 'moves' }" $missing
is $PROFILE "'find:', { ...new_, acct: 'moves', sync: true }" "0 moves"
is $PROFILE "'update:to:', { ...any, acct: 'moves', sync: true }, { sync: false }" 0
is $PROFILE "'find:', { ...old, acct: 'moves' }" "0 moves"
for flag in true false null; do is $PROFILE "'key:', $flag" "verified true, deleted 0"; done

# kept in the profile, and only there
skyroom quit MacTest -p $PROFILE > $TMP/out 2>&1 || fail quit
start $PROFILE
is $PROFILE "'find:', any" "0 two"
is $PROFILE-2 "'find:', any" $missing
is $PROFILE "'delete:', any" 0
is $PROFILE "'delete:', any" $missing
is $PROFILE "'find:', {}" -50
echo ok
