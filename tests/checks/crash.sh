#!/bin/zsh -f
# check: slow
# check: covers=src/host/skyroomd/crash/,src/host/skyroom/crash.m
# check: covers=tests/crash/
# When an app dies, `skyroom run` says why, and so does `skyroom crash` afterwards (docs/reference.md).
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
reported() {   # <program>: SkyRoom found the report, or there is one after all
  grep -q "macOS wrote no crash report for it" $TMP/err || return 0
  sleep 5
  made=(~/Library/Logs/DiagnosticReports/$1-*.ips(N)) known=(${(M)reports:#*/$1-*})
  (( $#made > $#known )) && return 0
  echo "again: macOS made no report of a crash of $1"
  return 1
}
crash() {   # <exit status> <how it crashes>
  for (( try = 1; try <= 4; try++ )); do
    skyroom run -p $PROFILE $TMP/$name $2 2> $TMP/err
    (( $? == $1 )) || fail "exit status after $2"
    (( ++runs ))
    report
    reported $name && return
  done
}

crash 139 segv
for text in "crashed: Segmentation fault" EXC_BAD_ACCESS "at 0x0000000000000000" "ReadNull + " "main + " "about to segv" "full report: "; do
  has $text "skyroom run"
done
pid=$(sed -n 's/.*(pid \([0-9]*\)) crashed.*/\1/p' $TMP/err)

crash 134 throw
for text in "'CrashTestException', reason: 'thrown on purpose'" "the exception was thrown at:" "Throw + "; do
  has $text "skyroom run"
done

uncaught() {   # <how it crashes> <why>: what the app printed about its exception, as macOS's report doesn't have it
  skyroom run --json --detach -p $PROFILE $TMP/$name $1 > $TMP/err 2>&1
  (( ++runs ))
  reports+=($(sed -n 's/.*"report":"\([^"]*\)".*/\1/p' $TMP/err))
  has "\"why\":\"$2" "skyroom run --json after $1"
}
uncaught throw "*** Terminating app due to uncaught exception 'CrashTestException', reason: 'thrown on purpose'"
for runtime in mono coreclr; do
  uncaught $runtime "System.InvalidOperationException: thrown on purpose"
  has "\"where\":\"$name:42\"" "skyroom run --json after $runtime"
done
skyroom crash $name -p $PROFILE > $TMP/err
has "   at Library.Call()" "skyroom crash after coreclr"

skyroom run $TMP/$name kill 2> $TMP/err
(( $? == 137 )) || fail "exit status after SIGKILL"
has "crashed: Killed" "skyroom run"

skyroom crash $pid > $TMP/err || fail "skyroom crash $pid"
has "ReadNull + " "skyroom crash $pid"
skyroom crash $name > $TMP/err || fail "skyroom crash $name"
has "crashed: Killed" "skyroom crash $name"
skyroom crash $TMP/$name -p default > $TMP/err || fail "skyroom crash <path> -p default"
has "crashed: Killed" "skyroom crash <path> -p default"
skyroom crash $name -p $PROFILE > $TMP/err || fail "skyroom crash -p"
has "crashed: Abort trap" "skyroom crash -p"
skyroom crash ${name%?} 2> /dev/null && fail "skyroom crash found a crash of an app whose name only begins so"
skyroom crash $name -p another 2> /dev/null && fail "skyroom crash -p found a crash of another profile"
skyroom crash --list > $TMP/err
(( $(grep -c "$name .* crashed" $TMP/err) == runs + 1 )) || fail "skyroom crash --list"
skyroom crash no-such-app 2> /dev/null && fail "skyroom crash for an app that never crashed"
skyroom eval $pid 1 2> $TMP/err
has "isn't running: it crashed (SIGSEGV)" "skyroom eval"
has "ReadNull + " "skyroom eval"

skyroom run -p $PROFILE $TMP/$name exit 2> $TMP/err
(( $? == 3 )) || fail "exit status of a program that exits"
grep -q crashed $TMP/err && fail "exiting is no crash"

# A crash is explained beside many old reports of the name, and one that is still being written
last=last$$ written=~/Library/Logs/DiagnosticReports/last$$-2020-01-01-0000
cp $TESTS/crashtest $TMP/$last
reports+=($written{10..39}.ips)
touch -t 202001010000 $written{10..39}.ips
beside() {   # <what>
  for (( try = 1; try <= 4; try++ )); do
    skyroom run $TMP/$last segv 2> $TMP/err
    report
    reported $last && break
  done
  has "full report: " "skyroom run beside $1"
}
beside "30 old reports"
reports+=(${written}40.ips)
print -n '{}\n{"pid":' > ${written}40.ips
touch -t 203801010000 ${written}40.ips   # still new, however long a busy Mac takes until the crash
beside "30 old reports and one that is still being written"

# Beyond 25 of one name macOS only marks the report that it has of the same crash
limit=limit$$
cp $TESTS/crashtest $TMP/$limit
for (( try = 1; try <= 40; try++ )); do
  skyroom run $TMP/$limit segv 2> $TMP/err
  report
  grep -q "Most likely it is the same as this earlier one:" $TMP/err && break
done
for text in "macOS wrote no report of this crash, as it has 25" "ReadNull + " "full report of the earlier one: "; do has $text "skyroom run beyond the limit"; done
for (( try = 1; try <= 4; try++ )); do   # now and then macOS takes an equal crash for a new one and does save it
  skyroom run --json --detach $TMP/$limit segv > $TMP/err 2>&1
  grep -qE '"(why|where|backtrace|report)"' $TMP/err || break
done
(( try <= 4 )) || fail "the reason of an earlier crash as that of this one"
has SIGSEGV "skyroom run --json"
skyroom run $TMP/$limit segv 2> $TMP/segv & segv=$!
skyroom run $TMP/$limit kill 2> $TMP/err
wait $segv
has "crashed: Killed" "skyroom run beside a crash beyond the limit"
grep -qE "ReadNull|earlier one" $TMP/err && fail "another's crash as that of a killed process"
for (( try = 1; try <= 4; try++ )); do
  skyroom run $TMP/$limit guard 2> $TMP/err
  grep -q "Most likely it is the same as this earlier one:" $TMP/err && break
done
for text in "crashed: Killed" "as it has 25" EXC_GUARD "CloseGuarded + "; do has $text "skyroom run of what macOS kills, beyond the limit"; done
rm -f ~/Library/Logs/DiagnosticReports/$limit-*.ips
for (( try = 1; try <= 4; try++ )); do
  skyroom run $TMP/$limit segv 2> $TMP/err
  grep -q "it stops at 25 for one executable name" $TMP/err && break
done
has "macOS wrote no crash report for it. It drops some when several processes crash at once, and it stops at 25" "skyroom run without the marked report"
echo ok
