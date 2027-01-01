#!/bin/zsh -f
# check: own-server parts=plain,sandbox
# check: covers=src/sim/shims/identity/,src/sim/sim.mk,src/sim/simns/daemons.c,src/sim/simns/daemons.h,src/host/skyroomd/server/simns.m
# An app and the runtime's daemons read made-up identifiers, not the Mac's (docs/system.md). Nothing here prints one.
fail() { echo "FAIL $1"; cat $TMP/out; exit 1; }
confined=()
[[ $PART == sandbox ]] && confined=(--sandbox)

umask 077
trap 'rm -f $TMP/known' EXIT
$TESTS/identity-mac known $TMP/known > $TMP/out || fail "what the Mac has"
for name in IOPlatformSerialNumber IOPlatformUUID "MAC address" unique-chip-id; do grep -qxF $name $TMP/out || fail "the Mac has no $name"; done
$TESTS/identity-mac read $TMP/known > $TMP/out
for place in "MobileGestalt SerialNumber" "GetProperty IOPlatformSerialNumber" gethostuuid; do grep -q "FOUND .* in $place$" $TMP/out || fail "a Mac program doesn't find $place"; done

skyroom run $confined --headless -p $PROFILE $TESTS/identity read $TMP/known > $TMP/out 2>&1 || fail "an app reads the Mac's identifiers"
for place in IORegistry sysctl; do grep -qxF "$place: read" $TMP/out || fail "the app read no $place"; done

# locationd keeps the serial number in its files
skyroom run $confined --detach --headless -p $PROFILE $APPS/SystemTest.app -show location > $TMP/out 2>&1 || fail "SystemTest"
skyroom privacy SystemTest -p $PROFILE grant location > $TMP/out 2>&1 || fail "privacy"
skyroom location SystemTest -p $PROFILE set 50.0875,14.4213 > $TMP/out 2>&1 || fail "location set"
skyroom eval SystemTest -p $PROFILE "await page.getByText('Locate once').click()" > $TMP/out 2>&1 || fail "Locate once"
for i in {1..100}; do skyroom logs SystemTest -p $PROFILE -n 200 > $TMP/out; grep -q "location 50.0875" $TMP/out && break; sleep 0.2; done
grep -q "location 50.0875" $TMP/out || fail "no location"

simns=$(ps -axEww -o pid=,command= | grep -F " SKYROOM_DATA=$SKYROOM_DATA " | grep -F "/simns --serve" | awk '{print $1}')
daemons=($(pgrep -P $simns))
(( $#daemons > 3 )) || fail "only $#daemons daemons"
for pid in $daemons; do
  libraries=$(lsof -p $pid 2> /dev/null) || continue   # it has ended
  [[ $libraries == */lib/(identity|xpcservices).dylib* ]] || fail "$(ps -o command= -p $pid) has its own way"
done
skyroom quit SystemTest -p $PROFILE
skyroom stop
[[ -s $SKYROOM_DATA/Library/Caches/locationd/cache_encryptedB.db ]] || fail "locationd has no files"
$TESTS/identity-mac files $TMP/known $SKYROOM_DATA > $TMP/out || fail "a daemon keeps the Mac's identifiers"
echo ok
