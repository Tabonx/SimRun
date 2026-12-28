#!/bin/zsh -f
# check: slow
# check: covers=src/host/simrund/crash/,src/host/simrun/crash.m
# check: covers=tests/crash/
# When an app dies, `simrun run` says why, and so does `simrun crash` afterwards (docs/reference.md).
fail() { echo "FAIL $1"; cat $TMP/err; exit 1; }
# macOS stops writing reports at 25 for one name, so the program has another one each time, and the reports are removed
name=crashtest$$ reports=()
cp $TESTS/crashtest $TMP/$name
trap '(( $#reports )) && rm -f $reports' EXIT
report() { reports+=($(sed -n 's/^full report: //p' $TMP/err)); }
has() { grep -qF -- "$1" $TMP/err || fail "$2 doesn't say \"$1\""; }

# The kernel reports only a few crashes at a time and none of the others ("Too many corpses being created"), so beside
# other checks that crash there may be no report at all. One that is there and wasn't found is no reason to try again.
runs=0
reported() {   # <program>: SimRun found the report, or there is one after all
  grep -q "macOS wrote no crash report for it" $TMP/err || return 0
  sleep 5
  made=(~/Library/Logs/DiagnosticReports/$1-*.ips(N)) known=(${(M)reports:#*/$1-*})
  (( $#made > $#known )) && return 0
  echo "again: macOS made no report of a crash of $1"
  return 1
}
crash() {   # <exit status> <how it crashes>
  for (( try = 1; try <= 4; try++ )); do
    simrun run -p $PROFILE $TMP/$name $2 2> $TMP/err
    (( $? == $1 )) || fail "exit status after $2"
    (( ++runs ))
    report
    reported $name && return
  done
}

crash 139 segv
for text in "crashed: Segmentation fault" EXC_BAD_ACCESS "at 0x0000000000000000" "ReadNull + " "main + " "about to segv" "full report: "; do
  has $text "simrun run"
done
pid=$(sed -n 's/.*(pid \([0-9]*\)) crashed.*/\1/p' $TMP/err)

crash 134 throw
for text in "'CrashTestException', reason: 'thrown on purpose'" "the exception was thrown at:" "Throw + "; do
  has $text "simrun run"
done

simrun run $TMP/$name kill 2> $TMP/err
(( $? == 137 )) || fail "exit status after SIGKILL"
has "crashed: Killed" "simrun run"

simrun crash $pid > $TMP/err || fail "simrun crash $pid"
has "ReadNull + " "simrun crash $pid"
simrun crash $name > $TMP/err || fail "simrun crash $name"
has "crashed: Killed" "simrun crash $name"
simrun crash $TMP/$name -p default > $TMP/err || fail "simrun crash <path> -p default"
has "crashed: Killed" "simrun crash <path> -p default"
simrun crash $name -p $PROFILE > $TMP/err || fail "simrun crash -p"
has "crashed: Abort trap" "simrun crash -p"
simrun crash ${name%?} 2> /dev/null && fail "simrun crash found a crash of an app whose name only begins so"
simrun crash $name -p another 2> /dev/null && fail "simrun crash -p found a crash of another profile"
simrun crash --list > $TMP/err
(( $(grep -c "$name .* crashed" $TMP/err) == runs + 1 )) || fail "simrun crash --list"
simrun crash no-such-app 2> /dev/null && fail "simrun crash for an app that never crashed"
simrun eval $pid 1 2> $TMP/err
has "isn't running: it crashed (SIGSEGV)" "simrun eval"
has "ReadNull + " "simrun eval"

simrun run -p $PROFILE $TMP/$name exit 2> $TMP/err
(( $? == 3 )) || fail "exit status of a program that exits"
grep -q crashed $TMP/err && fail "exiting is no crash"

# A crash is explained beside many old reports of the name, and one that is still being written
last=last$$ written=~/Library/Logs/DiagnosticReports/last$$-2020-01-01-0000
cp $TESTS/crashtest $TMP/$last
reports+=($written{10..39}.ips)
touch -t 202001010000 $written{10..39}.ips
beside() {   # <what>
  for (( try = 1; try <= 4; try++ )); do
    simrun run $TMP/$last segv 2> $TMP/err
    report
    reported $last && break
  done
  has "full report: " "simrun run beside $1"
}
beside "30 old reports"
reports+=(${written}40.ips)
print -n '{}\n{"pid":' > ${written}40.ips
touch -t 203801010000 ${written}40.ips   # still new, however long a busy Mac takes until the crash
beside "30 old reports and one that is still being written"
echo ok
