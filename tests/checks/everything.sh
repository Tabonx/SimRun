#!/bin/zsh -f
# check: own-server
# check: covers=src/host/running/,src/host/skyroomd/server/runs.m,src/host/skyroom/apps.m
# `skyroom list --all` finds this SkyRoom without being told about it, and says when it hangs (docs/architecture.md).
fail() { echo "FAIL $1"; cat $TMP/all.json; exit 1; }
# what `list --all` says of this SkyRoom: the value of a Python expression over it
ours() {
  skyroom list --all --json > $TMP/all.json || fail "list --all"
  python3 -c 'import json, os, sys
s = [s for s in json.load(open(sys.argv[1]))["servers"] if s["socket"] == os.environ["SKYROOMD_SOCKET"]]
print(eval(sys.argv[2], {"s": s[0]}) if len(s) == 1 else f"{len(s)} servers")' $TMP/all.json "$1"
}
cd $TMP
skyroom run --detach --headless -p $PROFILE $APPS/Hello.app > /dev/null || fail "launch"
[[ $(ours '[a["name"] for a in s["apps"]]') == "['Hello']" ]] || fail "the app"
[[ $(ours 's["apps"][0]["folder"]') == ${TMP:A} ]] || fail "the folder it was launched from"
[[ $(ours 's["apps"][0]["memory"] > 1 << 20 and s["memory"] > 1 << 20') == True ]] || fail "memory"
sleep 2
[[ $(ours 's["apps"][0]["unusedSeconds"] >= 2') == True ]] || fail "looking at the app counted as using it"
zmodload zsh/datetime
used=$EPOCHREALTIME
skyroom eval Hello true > /dev/null
unused=$(ours 's["apps"][0]["unusedSeconds"]')   # as of now: `list --all` waits up to 3 s for a SkyRoom that doesn't answer
(( unused < EPOCHREALTIME - used + 1 )) || fail "a script didn't count as using the app"

server=$(ours 's["pid"]')
kill -STOP $server
trap "kill -CONT $server" EXIT
[[ $(ours 's["error"]') == *"doesn't answer"* ]] || fail "a SkyRoom that hangs"
echo ok
