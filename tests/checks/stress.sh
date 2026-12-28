#!/bin/zsh -f
# check: own-server parts=launches,deaths timeout=600 slow
# check: covers=src/sim/simns/,src/host/simrund/server/simns.m,src/host/simrund/session/spawn
# check: covers=include/simns_proto.h
# Many launches, many apps at once, and every part of SimRun dying in the middle (docs/checks.md). LAUNCHES=200 for the long
# version.
setopt null_glob
fail() { echo "FAIL $1"; tail -20 $SIMRUND_LOG; exit 1; }
hello=$APPS/Hello.app program=$TESTS/crashtest
# this SimRun's processes: "<pid> <path>"
processes() { ps -axEww -o pid=,command= | grep -F " SIMRUN_DATA=$SIMRUN_DATA " | awk '{print $1, $2}' | grep -E "/(SimRun|simns|Hello|crashtest|RuntimeRoot.*|iOS)$"; }
pid_of() { processes | awk -v n="/$1" 'substr($2, length($2) - length(n) + 1) == n {print $1; exit}'; }
gone() { local i; for i in {1..100}; do [[ -z $(processes | grep -E "$1") ]] && return; sleep 0.1; done; processes; fail "$2"; }
# Hello but its launch template, a child of SimRun (an app it forked has the template's variables, but is its child)
apps() { ps -axEww -o ppid=,pid=,command= | grep -F " SIMRUN_DATA=$SIMRUN_DATA " | awk -v server="$(pid_of SimRun)" '$3 ~ /\/Hello$/ && !($1 == server && / SIMRUN_TEMPLATE=1 /)'; }
no_apps() { local i; for i in {1..100}; do [[ -z $(apps) ]] && return; sleep 0.1; done; apps | cut -c1-200; fail "$1"; }
launch() { simrun run -p ${1:-one} $hello > $TMP/hello.log 2>&1 & client=$!; ready ${1:-one}; }
ready() { local i; for i in {1..300}; do simrun eval Hello -p $1 true > /dev/null 2>&1 && return; sleep 0.2; done; fail "Hello ($1) never took a script"; }
program() { simrun run $program exit > $TMP/program.log 2>&1; (( $? == 3 )) || { cat $TMP/program.log; fail "$1"; }; }
memory() { top -l1 -pid $(pid_of SimRun) -stats mem | tail -1 | tr -dc 0-9; }
screens() { vmmap $(pid_of SimRun) | grep -cE 'SurfaceID.*(1206x2622|2622x1206)'; }
files() { lsof -p $(pid_of SimRun) 2> /dev/null | wc -l; }

if [[ ${PART:-launches} == launches ]]; then
n=${LAUNCHES:-20}
for i in {1..5}; do program "first launches"; done
before=$(memory) open=$(files)
for i in {1..$n}; do program "launch $i"; done
after=$(memory)
echo "$n launches: SimRun's memory $before -> $after MB, open files $((open)) -> $(($(files)))"
(( after - before < 15 )) || fail "SimRun grows with every launch"
(( $(files) - open < 10 )) || fail "SimRun leaves files open"

simrun run $ROOT/README.md > $TMP/program.log 2>&1 && fail "a text file ran"
program "SimRun after a launch that failed"

for i in {1..16}; do simrun run -p many-$i $hello > /dev/null 2>&1 & done
for i in {1..16}; do ready many-$i; done
(( $(simrun list | grep -c Hello) == 16 )) || fail "16 apps at once"
for i in {1..16}; do simrun quit Hello -p many-$i || fail "quit"; done
[[ -z $(simrun list) ]] || fail "apps left after quitting them"
echo "ok   16 apps at once"

launch
for i in {1..10}; do
  simrun set Hello -p one orientation=landscape-left > /dev/null && simrun set Hello -p one orientation=portrait > /dev/null || fail "turning"
  sleep 0.3
done
for i in {1..50}; do kept=$(screens); (( kept <= 5 )) && break; sleep 0.2; done
(( kept <= 5 )) || fail "SimRun keeps $kept pictures of a screen that turned"
simrun quit Hello -p one; wait $client
echo "ok   turns"

launch
simrun run $program connect-late > $TMP/program.log 2>&1 || { cat $TMP/program.log; fail "a late connection to Metal"; }
simrun eval Hello -p one true > /dev/null || fail "a late connection to Metal ends SimRun"
simrun quit Hello -p one; wait $client
echo "ok   late connection to Metal"
fi
[[ ${PART:-deaths} == deaths ]] || exit 0

launch
daemons=($(processes | awk '$2 ~ /\/iOS$|RuntimeRoot/ {print $1}'))
(( $#daemons )) || fail "no daemons to kill"
kill -9 $daemons
simrun eval Hello -p one true > /dev/null || fail "an app after its daemons were killed"
program "a launch after the daemons were killed"
simrun quit Hello -p one; wait $client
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
simrun stop
gone . "processes outlived SimRun"
for delay in 0.02 0.1 0.3 0.8; do
  simrun run $hello > /dev/null 2>&1 & client=$!
  sleep $delay
  kill -9 $client
  sleep 1.5
  no_apps "an app outlived a client that left $delay s after starting it"
  simrun stop 2> /dev/null
  gone . "processes outlived SimRun"
done
echo "ok   clients killed"

launch
kill -9 $(pid_of SimRun)
wait $client
(( $? == 1 )) || fail "the client's exit status when SimRun was killed"
gone . "processes outlived SimRun, which was killed"
launch
simrun quit Hello -p one || fail "quit"
echo "ok   SimRun killed"
