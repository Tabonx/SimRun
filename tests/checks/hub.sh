#!/bin/zsh -f
# check: own-server timeout=240 slow
# check: covers=src/host/skyroomd/hub/watch,src/host/skyroomd/hub/hub,src/host/skyroomd/hub/history,src/host/skyroomd/server/record.m,src/host/skyroomd/server/runs.m
# check: covers=tests/hub/,src/host/running/
# The overview follows launches even when the checkout, profile and app stay the same.
fail() { echo "FAIL $1"; cat $TMP/log; exit 1; }
mark() { from=$(( $(wc -l < $TMP/log) + 1 )); }
sees() { for i in {1..180}; do tail -n +$from $TMP/log | grep -qE "$1" && return; sleep 0.1; done; fail "missing: $1"; }
start() { skyroom run --detach --headless --mute -p $1 $APPS/Hello.app > /dev/null || fail "launch $1"; }

python3 - "$TMP" <<'PY'
import datetime, os, pathlib, plistlib, sys
root = pathlib.Path(sys.argv[1])
def record(i, **fields):
    folder = root / ('runs' if i % 2 else 'other')
    folder.mkdir(exist_ok=True)
    data = dict(launchID=f'run{i}', **fields)
    (folder / f'run{i}.plist').write_bytes(plistlib.dumps(data, fmt=plistlib.FMT_BINARY))

# Two 8 KB cuts, one inside a character. A live launch has taken over run6's log.
for i in (4, 5):
    (root / f'{i}.log').write_bytes(('č' * 10000 + '\nřádek\nlast' + '!' * (i - 4)).encode())
(root / '6.log').write_bytes(b'new launch')
os.utime(root / '6.log', (1, 1))
(root / '7.log').write_bytes(b'bad \xff\nlast')
(root / '8.log').write_bytes(('č' * 9000 + '!').encode())
(root / '9.log').write_bytes(b'of a run without a record')
for i in range(53):
    if i == 4:
        record(i, server=999999, started=datetime.datetime(2019, 1, 1), log=str(root / '4.log'))
        continue
    date = datetime.datetime(2020, 1, 1) + datetime.timedelta(hours=i)
    fields = dict(log=str(root / f'{i}.log')) if i in (5, 6, 7, 8, 9) else {}
    if i in (5, 7, 8):
        os.utime(root / f'{i}.log', (1, date.replace(tzinfo=datetime.timezone.utc).timestamp()))
    record(i, started=date, ended=date, crashed=i in [1, 3], **fields)
now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
record(53, server=os.getppid(), started=now, log=str(root / '6.log'))
PY
SKYROOMD_SOCKET=$TMP/history.sock SKYROOM_DATA=$TMP/history-data SKYROOMD_LOG=$TMP/history.log \
    $TESTS/hubtest rules -RunSidebar "All Runs" -RunFolders "(\"$TMP/other\")" || exit 1

# Replace the bundle while its server runs.
cp -Rc $ROOT/build/SkyRoom.app $TMP/SkyRoom.app
export SKYROOM_SERVER=$TMP/SkyRoom.app/Contents/MacOS/SkyRoom
$SKYROOM_SERVER --serve >> $SKYROOMD_LOG 2>&1 &
server=$!
for i in {1..100}; do [[ -S $SKYROOMD_SOCKET ]] && break; sleep 0.1; done
[[ -S $SKYROOMD_SOCKET ]] || fail "server didn't start"
start one
mv $TMP/SkyRoom.app $TMP/old.app
cp -Rc $ROOT/build/SkyRoom.app $TMP/SkyRoom.app
rm -rf $TMP/old.app
mkfifo $TMP/press
$TESTS/hubtest watch -socket $SKYROOMD_SOCKET -unused 8 < $TMP/press > $TMP/log 2>&1 &
hub=$!
exec 3> $TMP/press
trap 'kill -CONT $server 2> /dev/null; kill $hub 2> /dev/null' EXIT
from=1
sees "\+ server $server$"
sees '\+ one .* running .* picture'
start hidden
sees '\+ hidden .* unused'
sees '\+ one .* picture unused'
grep -q 'hidden .* picture' $TMP/log && fail "an invisible cell requested a picture"

first=$(awk '/^\+ one / { print $3; exit }' $TMP/log)
echo race >&3
sees 'guard kept the run'
for i in {1..180}; do
  [[ $(grep '^+ one ' $TMP/log | tail -1) == *unused && $(grep '^+ hidden ' $TMP/log | tail -1) == *unused ]] && break
  sleep 0.1
done
echo review >&3
sees 'did review'
mark
skyroom relaunch Hello -p one > /dev/null || fail "relaunch"
sees "\- one $first running"
sees '\+ one .* running .* unused'
second=$(awk '/^\+ one / { id = $3 } END { print id }' $TMP/log)
[[ -n $second && $first != $second ]] || fail "selection followed the new launch"
skyroom eval Hello -p hidden '1' > /dev/null || fail "use hidden again"
mark
echo confirm >&3
sees 'checked, kept 1'
tail -n +$from $TMP/log | grep -q 'stopping' && fail "review quit a replacement or a run used again"
mark
echo "stop $second" >&3
sees "\+ one $second stopping"
sees "\- one $second stopping"

mark
kill -STOP $server
sees '\+ hidden .* running .* no-answer'
mark
echo force-server >&3
sees "\- server $server"
exec 3>&-
wait $hub || fail "watch"
trap - EXIT
echo ok
