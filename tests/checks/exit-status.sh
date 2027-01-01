#!/bin/zsh -f
# `skyroom run` passes on arguments, output and exit status.
fail() { echo "FAIL $1"; exit 1; }
skyroom run -p $PROFILE $TESTS/kctest no-such-command 2> $TMP/err
(( $? == 2 )) || fail "exit status of a program that exits 2"
grep -q '^usage: kctest' $TMP/err || fail "stderr"
skyroom run -p $PROFILE $TESTS/kctest set someone secret | grep -q 'status 0' || fail "stdout through a pipe"
skyroom run $TMP/nothing 2>&1 | grep -q 'No such file' || fail "error for a missing app"
skyroom eval no-such-app 1 2>&1 | grep -q 'No running app matches' || fail "error for an app that isn't running"

# quitting an app lets it end by itself (applicationWillTerminate), not with the SIGKILL that follows
skyroom run -p $PROFILE $APPS/Hello.app > $TMP/log 2>&1 &
run=$!
until skyroom eval Hello -p $PROFILE true 2>/dev/null; do kill -0 $run || fail "Hello didn't start: $(<$TMP/log)"; sleep 0.2; done
echo "if (true) {
  console.log('from stdin')
}" | skyroom eval Hello -p $PROFILE - | grep -q 'from stdin' || fail "eval - runs the script on stdin"
skyroom quit Hello -p $PROFILE || fail "quit"
wait $run
(( $? == 0 )) || fail "a quit app's exit status isn't 0"

# a program without a bundle ID doesn't answer to every name
skyroom run -p $PROFILE $TESTS/crashtest sleep > $TMP/log 2>&1 &
run=$!
until skyroom list | grep -q "crashtest.*$PROFILE"; do kill -0 $run || fail "crashtest didn't start: $(<$TMP/log)"; sleep 0.2; done
skyroom quit no-such-app -p $PROFILE 2> /dev/null && fail "quitting an app that isn't running quit another one"
skyroom quit crashtest -p $PROFILE || fail "quit crashtest"
wait $run
echo ok
