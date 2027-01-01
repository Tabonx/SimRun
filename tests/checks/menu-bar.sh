#!/bin/zsh -f
# check: any-runtime
# check: covers=src/host/skyroomd/interface/,src/host/skyroomd/crash/,src/host/skyroomd/hub/
# The menu of the menu bar item: what needs the person comes first, which crashes do, and that looking at one
# in the overview counts (docs/architecture.md).
fail() { echo "FAIL $1"; cat $TMP/menu; exit 1; }
mkdir $TMP/runs $TMP/agents
python3 - $TMP/runs <<'P'
import datetime, plistlib, sys
now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
def run(name, minutes, crashed, by='person', app=None, **exit):
    began = now - datetime.timedelta(minutes=minutes)
    record = dict(launchID=name, title=app or name, bundleID=f'dev.{app or name}', by=by, started=began, ended=began, crashed=crashed, server=1, exit=exit)
    plistlib.dump(record, open(f'{sys.argv[1]}/{name}.plist', 'wb'))
run('Mine', 5, True, why='Index out of range', where='FeedStore.swift:88', reason='crashed (SIGTRAP)')
run('Unexplained', 9, True, reason='crashed (SIGSEGV)')
run('Agents', 4, True, by='agent', reason='crashed (SIGTRAP)')
run('before', 8, True, app='Again', reason='crashed (SIGTRAP)')
run('after', 3, False, app='Again', reason='was quit')
open(f'{sys.argv[1]}/half.plist', 'wb').write(b'bplist00')
sys.argv[1] += '/../agents'
for i in range(60):
    run(f'Newer{i}', 1, False, by='agent', reason='was quit')
P
# one at a time on this Mac: what was seen is in the settings of every hubtest
lockf -k /tmp/skyroom-menu-bar.lock env SKYROOMD_LOG=$TMP/skyroomd.log SKYROOMD_SOCKET=$TMP/s.sock SKYROOM_DATA=$TMP/data $TESTS/hubtest menu $TMP/runs -RunFolders "(\"$TMP/agents\")" > $TMP/menu || fail "hubtest"
has() { grep -qxF -- "$1" $TMP/menu || fail "not in the menu: $1"; }
line() { [[ $(sed -n $1p $TMP/menu) == $2 ]] || fail "$3"; }
line 1 "SkyRoom Dev, 11 runs, Mine crashed, Unexplained crashed, a server doesn’t answer" "the summary"
line 2 "Mine crashed | Yours · Index out of range, FeedStore.swift:88" "the newest crash isn't first"
line 3 "Unexplained crashed | Yours · crashed (SIGSEGV)" "a crash without a report"
line 4 "SkyRoom doesn’t answer | /tmp/two" "a server that hangs"
grep -qE "Agents|Again" $TMP/menu && fail "what doesn't need the person"
has "App0 | one, main (a/one) · dark · You"
has "App0 | one, main (a/one) · list-dark · Agent"
has "App1 | one, main (a/one) · Agent"
has "App1 | one, main (b/one) · Agent"
(( $(sed "/^== seen/,\$d" $TMP/menu | grep -c "^App") == 8 )) || fail "not 8 runs"
has "Show 3 More | "
has "Review 1 Unused… | "
sed '1,/^== seen/d' $TMP/menu > $TMP/seen
[[ $(head -1 $TMP/seen) == "SkyRoom Dev, 11 runs, Unexplained crashed, a server doesn’t answer" ]] || fail "the crash seen in the overview keeps its mark"
echo ok
