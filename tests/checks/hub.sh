#!/bin/zsh -f
# check: own-server timeout=120
# The hub's list stays true whatever SimRun does, and its buttons work then too (docs/hub.md).
fail() { echo "FAIL $1"; cat $TMP/log; exit 1; }
mark() { from=$(( $(wc -l < $TMP/log) + 1 )); }
sees() { for i in {1..150}; do tail -n +$from $TMP/log | grep -qE "$1" && return; sleep 0.1; done; fail "${2:-the hub doesn't say: $1}"; }
start() { simrun run --detach --headless -p $1 $APPS/Hello.app > /dev/null || fail "launch $1"; }
pid() { simrun list | awk -v p=$1 '$0 ~ " " p " " { print $1 }'; }

# a SimRun whose build has been replaced since it started
cp -Rc $ROOT/build/SimRun.app $TMP/SimRun.app
export SIMRUN_SERVER=$TMP/SimRun.app/Contents/MacOS/SimRun
start one
mv $TMP/SimRun.app $TMP/old.app
cp -Rc $ROOT/build/SimRun.app $TMP/SimRun.app
rm -rf $TMP/old.app
server=$(simrun status --json | python3 -c 'import json, sys; print(json.load(sys.stdin)["pid"])')
mkfifo $TMP/press
$TESTS/hubtest watch -socket $SIMRUND_SOCKET < $TMP/press > $TMP/log 2>&1 &
hub=$!
exec 3> $TMP/press
trap 'kill -CONT $server 2> /dev/null; kill $hub 2> /dev/null' EXIT
from=1
sees "\+ server $server$"
sees '\+ Hello app-1 running .* picture'

mark; start two
sees '\+ Hello app-2 running'
mark; kill -9 $(pid two)
sees '\+ Hello app-2 ended'
mark; echo 'stop app-2' >&3
sees 'did stop app-2'
mark; start two
sees '\+ Hello app-2 running' "an app started again has another card"
grep -q problem: $TMP/log && fail "stopping an app that has ended is a problem"
mark; echo 'stop app-2' >&3
sees '\+ Hello app-2 stopping'
sees '\- Hello app-2 stopping'

mark; kill -STOP $server
sees '\+ Hello app-1 running .* no-answer' "the apps of a SimRun that hangs are gone"
echo 'stop app-1' >&3
sees '\+ Hello app-1 stopping .* overdue'
mark; echo 'force app-1' >&3
sees '\- Hello app-1 stopping'
mark; kill -CONT $server
sees "\+ server $server$"

mark; start three
sees '\+ Hello app-3 running'
kill -STOP $server
mark; echo stop-server >&3
sees "\+ server $server .*overdue"
mark; echo force-server >&3
sees "\- server $server"
exec 3>&-
wait $hub || fail "hubtest"
echo ok
