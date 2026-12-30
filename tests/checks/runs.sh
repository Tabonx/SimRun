#!/bin/zsh -f
# check: own-server slow
# check: covers=src/host/skyroomd/server/record.m,src/host/skyroomd/server/lookup.m,src/host/skyroomd/server/runwindow.m,src/host/skyroomd/server/runs.m,src/host/skyroomd/server/launches.m,src/host/skyroomd/server/skyroomd.m
# The life of a run: whose it is, what a command is checked against, what is left of it on disk, and that a person's Quit
# ends neither it nor its SkyRoom, and that an app runs once in a profile (docs/architecture.md).
fail() { echo "FAIL $1"; tail -20 $SKYROOMD_LOG; exit 1; }
cat > $TMP/ask.py <<'P'
import json, os, plistlib, socket, struct, sys
s = socket.socket(socket.AF_UNIX)
s.connect(os.environ['SKYROOMD_SOCKET'])
data = plistlib.dumps(json.loads(sys.argv[1]), fmt=plistlib.FMT_BINARY)
s.sendall(struct.pack('=I', len(data)) + data)
size = struct.unpack('=I', s.recv(4, socket.MSG_WAITALL))[0]
print(json.dumps(plistlib.loads(s.recv(size, socket.MSG_WAITALL)), default=str))
P
ask() { python3 $TMP/ask.py $1; }
of() { python3 -c "import json, sys; d = json.load(sys.stdin); print($1)"; }   # of <expression on the reply d>
run() { of "next((i['$2'] for i in d['instances'] if i.get('profile') == '$1'), '')" <<< "$(ask '{"action": "list"}')"; }   # run <profile> <key>
launch='import os, subprocess, sys; sys.exit(subprocess.call(["skyroom", "run", "--detach", "--headless", "-p", sys.argv[1], os.environ["APPS"] + "/Hello.app"], stdout=subprocess.DEVNULL))'
print -r -- $launch > $TMP/gemini
print -r -- $launch > $TMP/build.py
runs=$(dirname $SKYROOMD_SOCKET)/runs
waits() { for i in {1..100}; do eval $1 && return; sleep 0.1; done; fail $2; }   # what is on disk comes a moment later
record() { plutil -extract $2 raw -o - $runs/$1.plist; }

mkdir -p $runs
for i in {1..60}; do plutil -create binary1 $runs/old-$i.plist; done
touch -t 202001010000 $runs/old-*
for i in {10..69}; do   # one a minute, on the day before
  print '{"by": "person"}' | plutil -convert binary1 -o $runs/mine-$i.plist -
  touch -t 20191231$(( i / 60 + 10 ))$(printf %02d $(( i % 60 ))) $runs/mine-$i.plist
done
python3 $TMP/gemini agent || fail "launch by an agent's script"
python3 $TMP/build.py plain || fail "launch by a script"
[[ $(run agent owner) == gemini && $(run agent by) == agent ]] || fail "an agent's script isn't its run's owner: $(run agent owner)"
mkdir -p $TMP/node_modules/@anthropic-ai/claude-agent-sdk
print -r -- $launch > $TMP/node_modules/@anthropic-ai/claude-agent-sdk/cli.js
python3 $TMP/node_modules/@anthropic-ai/claude-agent-sdk/cli.js sdk && [[ $(run sdk owner) == claude-agent-sdk ]] || fail "an agent's package isn't its run's owner: $(run sdk owner)"
skyroom quit Hello -p sdk || fail "quit"
[[ $(run plain owner) != (python3|Python|build*) ]] || fail "a plain script is an owner"
waits '(( $(ls $runs/old-* | wc -l) == 50 ))' "old runs pile up"
waits '[[ $(cd $runs; print mine-*) == $(print mine-{20..69}.plist) ]]' "newer runs pushed out a person's, or not the oldest first"

first=$(run agent launchID)
skyroom relaunch Hello -p agent > /dev/null || fail "relaunch"
second=$(run agent launchID)
[[ -n $second && $second != $first && $(run agent owner) == gemini ]] || fail "the relaunched app isn't another run of the same owner"
[[ $(ask '{"action": "quit", "instance": "'$first'"}' | of 'd["code"]') == app_exited ]] || fail "a command for the ended run"
[[ $(run agent launchID) == $second ]] || fail "it reached the run that took its place"
waits '[[ -s $runs/$first.jpeg && $(record $first crashed) == false && $(record $first exit.reason) == "was quit" ]]' "record of an app that was quit"
record $second ended 2> /dev/null && fail "a running app has ended"

copies() { of "len([i for i in d['instances'] if i.get('profile') == '$1'])" <<< "$(ask '{"action": "list"}')"; }   # copies <profile>
twice() {   # twice <profile> <arguments of skyroom>: at once
  local first; skyroom ${@:2} > $TMP/first 2>&1 & first=$!
  skyroom ${@:2} > $TMP/second 2>&1; local second=$?; wait $first; results="$? $second"
  [[ $(copies $1) == 1 ]] || fail "$(copies $1) copies in one profile after two at once: $*"
}
twice once run --detach --headless -p once $APPS/Hello.app
[[ $results == ("0 7"|"7 0") ]] || fail "two launches at once ended with $results"
ended=$(run once launchID)
skyroom quit Hello -p once || fail "quit"
twice once relaunch $ended
holder=$(run once launchID)
skyroom relaunch $ended > /dev/null 2> $TMP/err; [[ $? == 7 && $(run once launchID) == $holder && $(copies once) == 1 ]] || { cat $TMP/err; fail "relaunch of an ended run while another has its profile"; }
skyroom quit Hello -p once || fail "quit"

skyroom run --headless -p attached $APPS/Hello.app > /dev/null 2>&1 &
waits '[[ -n $(run attached launchID) ]]' "launch in a terminal"
skyroom relaunch Hello -p attached > /dev/null || fail "relaunch of a terminal's run"
[[ $(run attached log) == ${SKYROOMD_LOG:h}/apps/Hello-attached.log ]] || fail "a relaunched terminal's run logs to: $(run attached log)"
skyroom quit Hello -p attached || fail "quit"

# macOS stops writing reports at 25 for one name
name=crashtest$$; cp $TESTS/crashtest $TMP/$name
skyroom run $TMP/$name segv > $TMP/crash 2>&1
rm -f "$(sed -n 's/^full report: //p' $TMP/crash)"
waits 'crash=$(grep -l $name $runs/*.plist) && [[ $(record $crash:t:r exit.why) == KERN_INVALID_ADDRESS* && $(record $crash:t:r crashed) == true && $(record $crash:t:r exit.signal) == SIGSEGV ]]' "record of a crash"

server=$(skyroom status --json | of 'd["pid"]')
osascript -l JavaScript -e "ObjC.import('AppKit'); \$.NSRunningApplication.runningApplicationWithProcessIdentifier($server).terminate" > /dev/null || fail "quit it as a person does"
sleep 1
kill -0 $server && [[ $(run agent launchID) == $second ]] || fail "a person's Quit ended SkyRoom or its apps"
[[ $(ask '{"action": "retire"}' | of 'd["code"]') == in_use ]] || fail "it retired from its apps"
skyroom quit Hello -p agent && skyroom quit Hello -p plain || fail "quit"
[[ $(ask '{"action": "retire"}' | of 'd["ok"]') == True ]] || fail "it doesn't retire after a person's Quit"
while kill -0 $server 2> /dev/null; do sleep 0.1; done
[[ -n $(record $second ended) ]] || fail "the record didn't outlive SkyRoom"
echo ok
