#!/bin/zsh -f
# check: own-server parts=launches,deaths timeout=600 slow
# check: covers=src/sim/simns/,src/host/skyroomd/server/simns.m,src/host/skyroomd/session/spawn
# check: covers=include/simns_proto.h
# Many launches, many apps at once, and every part of SkyRoom dying in the middle (docs/checks.md). LAUNCHES=200 for the long
# version.
setopt null_glob
fail() { echo "FAIL $1"; tail -20 $SKYROOMD_LOG; exit 1; }
hello=$APPS/Hello.app program=$TESTS/crashtest
# this SkyRoom's processes: "<pid> <path>"
processes() { ps -axEww -o pid=,command= | grep -F " SKYROOM_DATA=$SKYROOM_DATA " | awk '{print $1, $2}' | grep -E "/(SkyRoom|simns|Hello|crashtest|RuntimeRoot.*|iOS)$"; }
pid_of() { processes | awk -v n="/$1" 'substr($2, length($2) - length(n) + 1) == n {print $1; exit}'; }
gone() { local i; for i in {1..100}; do [[ -z $(processes | grep -E "$1") ]] && return; sleep 0.1; done; processes; fail "$2"; }
# Hello but its launch template, a child of SkyRoom (an app it forked has the template's variables, but is its child)
apps() { ps -axEww -o ppid=,pid=,command= | grep -F " SKYROOM_DATA=$SKYROOM_DATA " | awk -v server="$(pid_of SkyRoom)" '$3 ~ /\/Hello$/ && !($1 == server && / SKYROOM_TEMPLATE=1 /)'; }
no_apps() { local i; for i in {1..100}; do [[ -z $(apps) ]] && return; sleep 0.1; done; apps | cut -c1-200; fail "$1"; }
launch() { skyroom run -p ${1:-one} $hello > $TMP/hello.log 2>&1 & client=$!; ready ${1:-one}; }
ready() { local i; for i in {1..300}; do skyroom eval Hello -p $1 true > /dev/null 2>&1 && return; sleep 0.2; done; fail "Hello ($1) never took a script"; }
program() { skyroom run $program exit > $TMP/program.log 2>&1; (( $? == 3 )) || { cat $TMP/program.log; fail "$1"; }; }
memory() { top -l1 -pid $(pid_of SkyRoom) -stats mem | tail -1 | tr -dc 0-9; }
screens() { vmmap $(pid_of SkyRoom) | grep -cE 'SurfaceID.*(1206x2622|2622x1206)'; }
files() { lsof -p $(pid_of SkyRoom) 2> /dev/null | wc -l; }

if [[ ${PART:-launches} == launches ]]; then
n=${LAUNCHES:-20}
for i in {1..5}; do program "first launches"; done
before=$(memory) open=$(files)
for i in {1..$n}; do program "launch $i"; done
after=$(memory)
echo "$n launches: SkyRoom's memory $before -> $after MB, open files $((open)) -> $(($(files)))"
(( after - before < 15 )) || fail "SkyRoom grows with every launch"
(( $(files) - open < 10 )) || fail "SkyRoom leaves files open"

skyroom run $ROOT/README.md > $TMP/program.log 2>&1 && fail "a text file ran"
program "SkyRoom after a launch that failed"

for i in {1..16}; do skyroom run -p many-$i $hello > /dev/null 2>&1 & done
for i in {1..16}; do ready many-$i; done
(( $(skyroom list | grep -c Hello) == 16 )) || fail "16 apps at once"
for i in {1..16}; do skyroom quit Hello -p many-$i || fail "quit"; done
[[ -z $(skyroom list) ]] || fail "apps left after quitting them"
echo "ok   16 apps at once"

launch
for i in {1..10}; do
  skyroom set Hello -p one orientation=landscape-left > /dev/null && skyroom set Hello -p one orientation=portrait > /dev/null || fail "turning"
  sleep 0.3
done
for i in {1..50}; do kept=$(screens); (( kept <= 5 )) && break; sleep 0.2; done
(( kept <= 5 )) || fail "SkyRoom keeps $kept pictures of a screen that turned"
skyroom quit Hello -p one; wait $client
echo "ok   turns"

launch
skyroom run $program connect-late > $TMP/program.log 2>&1 || { cat $TMP/program.log; fail "a late connection to Metal"; }
skyroom eval Hello -p one true > /dev/null || fail "a late connection to Metal ends SkyRoom"
skyroom quit Hello -p one; wait $client
echo "ok   late connection to Metal"
fi
[[ ${PART:-deaths} == deaths ]] || exit 0

launch
daemons=($(processes | awk '$2 ~ /\/iOS$|RuntimeRoot/ {print $1}'))
(( $#daemons )) || fail "no daemons to kill"
kill -9 $daemons
skyroom eval Hello -p one true > /dev/null || fail "an app after its daemons were killed"
program "a launch after the daemons were killed"
skyroom quit Hello -p one; wait $client
echo "ok   daemons killed"

launch
kill -9 $(pid_of simns)
wait $client
grep -q "simns died" $TMP/hello.log || fail "the client isn't told that simns died"
launch
(( $(processes | grep -c "/simns$") == 1 )) || fail "more than one simns"
echo "ok   simns killed"

[[ -n $(apps) ]] || fail "no app to outlive its client"
kill -9 $client
no_apps "an app outlived its client"
skyroom stop
gone . "processes outlived SkyRoom"
for delay in 0.02 0.1 0.3 0.8; do
  skyroom run $hello > /dev/null 2>&1 & client=$!
  sleep $delay
  kill -9 $client
  sleep 1.5
  no_apps "an app outlived a client that left $delay s after starting it"
  skyroom stop 2> /dev/null
  gone . "processes outlived SkyRoom"
done
echo "ok   clients killed"

launch
kill -9 $(pid_of SkyRoom)
wait $client
(( $? == 1 )) || fail "the client's exit status when SkyRoom was killed"
gone . "processes outlived SkyRoom, which was killed"
launch
skyroom quit Hello -p one || fail "quit"
echo "ok   SkyRoom killed"
