#!/bin/zsh -f
# check: own-server env=SKYROOM_APP_IDLE=5 slow
# check: covers=src/host/skyroomd/server/skyroomd.m
# SkyRoom quits a headless app nobody uses any more, and only such a one (docs/reference.md).
fail() { echo "FAIL $1"; tail -20 $SKYROOMD_LOG; exit 1; }
runs() { skyroom list | grep -q "Hello.* $1 "; }
start() { skyroom run --detach --headless -p $1 $APPS/Hello.app > /dev/null || fail "launch $1"; }

skyroom run --headless -p waited-for $APPS/Hello.app > /dev/null 2>&1 &
until runs waited-for; do kill -0 $! || fail "launch waited-for"; sleep 0.2; done
start scripted
skyroom eval Hello -p scripted 'await new Promise(r => setTimeout(r, 12000))' &
script=$!
start forgotten
for i in {1..100}; do runs forgotten || break; sleep 0.2; done
runs forgotten && fail "the forgotten app still runs"
skyroom eval Hello -p forgotten 1 2> $TMP/err
(( $? == 6 )) || fail "exit status for the app that was ended"
grep -q "was ended: nobody had used it for" $TMP/err || { cat $TMP/err; fail "no reason given"; }
wait $script || fail "an app was ended while a script ran in it"
runs scripted || fail "an app was ended right after its script"
runs waited-for || fail "an app was ended that skyroom run waits for"
skyroom relaunch Hello -p forgotten > /dev/null || fail "relaunch"
echo ok
