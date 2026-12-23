#!/bin/zsh -f
# When an app dies, `simrun run` says why, and so does `simrun crash` afterwards (docs/crashes.md).
fail() { echo "FAIL $1"; cat $TMP/err; exit 1; }
has() { grep -qF -- "$1" $TMP/err || fail "$2 doesn't say \"$1\""; }

simrun run -p $PROFILE $TESTS/crashtest segv 2> $TMP/err
(( $? == 139 )) || fail "exit status after SIGSEGV"
for text in "crashed: Segmentation fault" EXC_BAD_ACCESS "at 0x0000000000000000" "ReadNull + " "main + " "about to segv" "full report: "; do
  has $text "simrun run"
done
pid=$(sed -n 's/.*(pid \([0-9]*\)) crashed.*/\1/p' $TMP/err)

simrun run -p $PROFILE $TESTS/crashtest throw 2> $TMP/err
(( $? == 134 )) || fail "exit status after an exception"
for text in "'CrashTestException', reason: 'thrown on purpose'" "the exception was thrown at:" "Throw + "; do
  has $text "simrun run"
done

simrun run -p $PROFILE $TESTS/crashtest kill 2> $TMP/err
(( $? == 137 )) || fail "exit status after SIGKILL"
has "crashed: Killed" "simrun run"

simrun crash $pid > $TMP/err || fail "simrun crash $pid"
has "ReadNull + " "simrun crash $pid"
simrun crash crashtest > $TMP/err || fail "simrun crash crashtest"
has "crashed: Killed" "simrun crash crashtest"
simrun crash --list > $TMP/err
(( $(grep -c "crashtest .* crashed" $TMP/err) == 3 )) || fail "simrun crash --list"
simrun crash no-such-app 2> /dev/null && fail "simrun crash for an app that never crashed"
simrun eval $pid 1 2> $TMP/err
has "it crashed (simrun crash $pid says why)" "simrun eval"

simrun run -p $PROFILE $TESTS/crashtest exit 2> $TMP/err
(( $? == 3 )) || fail "exit status of a program that exits"
grep -q crashed $TMP/err && fail "exiting is no crash"
echo ok
