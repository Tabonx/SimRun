#!/bin/zsh -f
# check: timeout=400 slow any-runtime
# check: covers=src/host/skyroomd/hub/simdevice
# The overview sees a simulator boot, shows its screen and shuts it down (docs/architecture.md).
name=skyroom-check-hub-$$
fail() { echo "FAIL $1"; cat $TMP/log; exit 1; }
sees() { for i in {1..$2}; do grep -qE "$1" $TMP/log && return; sleep 0.1; done; fail "the overview doesn't say: $1"; }
udid=$(xcrun simctl create $name 'iPhone 17' 2> $TMP/why) || { echo "no simulator can be made: $(< $TMP/why)"; exit 77; }
trap 'kill $hub 2> /dev/null; xcrun simctl shutdown $udid 2> /dev/null; xcrun simctl delete $udid' EXIT
mkfifo $TMP/press
$TESTS/hubtest watch -simulators $name < $TMP/press > $TMP/log 2>&1 &
hub=$!
exec 3> $TMP/press
xcrun simctl boot $udid || fail "boot"
sees "\+ $name $udid running .* picture" 3000
echo "stop $name" >&3
sees "\+ $name $udid stopping" 50
sees "\- $name $udid stopping" 600
xcrun simctl list devices | grep -q "$udid.*(Shutdown)" || fail "it isn't shut down"
echo ok
