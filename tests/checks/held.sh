#!/bin/zsh -f
# check: own-server parts=ios,mac macos=mac
# check: covers=src/host/skyroomd/session/session,src/host/skyroomd/session/template,src/host/skyroomd/server/runs.m
# An app that a debugger holds, or that is stopped, quits at once, says so and can run again.
fail() { echo "FAIL $1"; cat $TMP/out 2> /dev/null; exit 1; }
start() { skyroom run --detach --headless -p $PROFILE $app > $TMP/out 2>&1 || fail "launch $1"; }
app=$APPS/Hello.app name=Hello
[[ $PART == mac ]] && app=$APPS/MacTest.app name=MacTest

typeset -F SECONDS
for templates how in 1 attach 0 breakpoint; do
  export SKYROOM_TEMPLATES=$templates
  start "one to hold"
  pid=$(skyroom list --json | plutil -extract apps.0.pid raw -)
  until_end=$TMP/until-end-$how said=$TMP/said-$how
  mkfifo $until_end
  $TESTS/debugger $pid $how < $until_end > $said 2>&1 &
  debugger=$!
  exec 3> $until_end
  until [[ -s $said ]]; do sleep 0.1; done
  [[ $(<$said) == held ]] || fail "hold it: $(<$said)"
  SECONDS=0
  skyroom quit $name -p $PROFILE > $TMP/out 2>&1 || fail "quit one that is held ($how)"
  (( SECONDS < 2.5 )) || fail "it took $SECONDS s ($how)"
  grep -q "its process $pid is still there: debugger (pid $debugger) of " $TMP/out || fail "who holds it ($how)"
  start "another while the first is held"
  [[ $(skyroom eval $name -p $PROFILE '1 + 1' 2>&1) == 2 ]] || fail "the other doesn't work"
  exec 3>&-
  wait $debugger
  skyroom quit $name -p $PROFILE > $TMP/out 2>&1 || fail "quit the other"
  grep -q "still there" $TMP/out && fail "the other is held too"
done

start "one to stop"
kill -STOP $(skyroom list --json | plutil -extract apps.0.pid raw -)
skyroom quit $name -p $PROFILE > $TMP/out 2>&1 || fail "quit one that is stopped"
grep -q "its main thread didn't answer, so it was killed" $TMP/out || fail "why it was killed"
start "one after that"
echo ok
