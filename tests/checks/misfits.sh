#!/bin/zsh -f
# check: own-server parts=ios,mac macos=mac timeout=180
# check: covers=src/sim/common/hook.h,src/sim/shims/xctest/daemon.m,src/host/skyroom/apps.m,src/host/skyroom/launch.m
# check: covers=src/host/skyroomd/server/runs.m,src/host/skyroomd/server/run.m,src/host/skyroomd/server/detached.m,src/host/skyroomd/isolation/
# `skyroom run` and `skyroom status` tell of methods that a system has lost or changed, and of nothing on one that SkyRoom knows.
fail() { echo "FAIL $1"; cat $TMP/{out,err} 2> /dev/null; exit 1; }
known() {
  skyroom run --detach --headless -p $PROFILE $app > $TMP/out || fail "launch"
  grep -q "can't fit" $TMP/out && fail "something is missing ($1)"
  [[ $(skyroom status --json | plutil -extract misfits json -o - -) == '{}' ]] || fail "status names something ($1)"
  skyroom quit $name -p $PROFILE || fail "quit"
}
name=Hello library=$TESTS/misfit.dylib confined=(--sandbox) ui=(SUIUITests/testStepperCounts $ROOT/build/xctest/SUI.xctestrun)
[[ $PART == mac ]] && name=MacTest library=$TESTS/misfit-mac.dylib confined=() ui=(MacUITests/testText $ROOT/build/xctest/mac/MacTest.xctestrun)   # every macOS app is confined
app=$APPS/$name.app
known "at first"

# confined, so that the first to tell may hardly write anywhere
skyroom run $confined --detach --headless -p $PROFILE --insert $library $app > $TMP/out || fail "launch with the library"
(( $(grep -c "^runs without: some of launch/misfit, which SkyRoom can't fit into" $TMP/out) == 1 )) || fail "run --detach"
skyroom list --json | grep -q '"lacks":\[.*launch/misfit' || fail "lacks"
skyroom quit $name -p $PROFILE || fail "quit"

skyroom run --headless -p $PROFILE --insert $library $app > /dev/null 2> $TMP/err &
run=$!
until grep -q "can't fit" $TMP/err; do kill -0 $run || fail "run said nothing"; sleep 0.1; done
skyroom quit $name -p $PROFILE || fail "quit"
wait $run || fail "its exit status"
(( $(grep -c "^skyroom: the app runs without some of launch/misfit, " $TMP/err) == 1 )) || fail "run"
grep -q goneFromThisSystem $TMP/err && fail "the app's output has the methods"

skyroom status > $TMP/out || fail "status"
(( $(grep -c '^  launch/misfit: ' $TMP/out) == 2 )) || fail "status doesn't name each method once"
grep -q '^  launch/misfit: -\[NSObject goneFromThisSystem\] is missing$' $TMP/out || fail "a method that is gone"
grep -q '^  launch/misfit: -\[NSObject performSelector:withObject:\] is now @' $TMP/out || fail "a method that takes something else"

# one that crashes for it
MISFIT_CRASH=1 skyroom run --detach --headless -p $PROFILE --insert $library $app > /dev/null 2> $TMP/err && fail "the app didn't crash"
(( $(grep -c "^It runs without some of launch/misfit, " $TMP/err) == 1 )) || fail "run --detach of an app that crashes"
MISFIT_CRASH=1 skyroom run --headless -p $PROFILE --insert $library $app > /dev/null 2> $TMP/err && fail "the app didn't crash here"
(( $(grep -c "^skyroom: the app runs without some of launch/misfit, " $TMP/err) == 1 )) || fail "run of an app that crashes"

# XCUIApplication launches its app as `skyroom run` does
skyroom test -p $PROFILE --only $ui > $TMP/out 2>&1 || fail "a UI test"

skyroom stop || fail "stop"
known "after another start"
echo ok
