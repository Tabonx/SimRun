#!/bin/zsh -f
# check: own-server slow
# check: covers=src/sim/simshell/,src/host/simrund/device/
# What the first launch on a device works out is kept for every SimRun on the Mac (docs/fidelity.md).
fail() { echo "FAIL $1"; cat $TMP/*.log; exit 1; }
export SIMRUN_METRICS=$TMP/metrics
launch() { simrun run --detach --headless --mute "${@:2}" $APPS/Hello.app > /dev/null || fail "launch"; simrun logs Hello > $TMP/$1.log; simrun stop; }

launch first
files=($SIMRUN_METRICS/*(N))
(( $#files == 1 )) || fail "the metrics aren't kept"
grep -q simshell $TMP/first.log && fail "simshell complained"
before=$(stat -f '%i %m' $files)
export SIMRUN_DATA=$TMP/other-data
launch second --sandbox
[[ $(stat -f '%i %m' $files) == $before ]] || fail "worked out again for another data directory"
grep -q "simshell" $TMP/second.log && fail "a confined app can't read them"
rm $files
launch third --sandbox
[[ -e $files[1] ]] || fail "a confined app can't keep them"

# The folders of runtimes that are gone go, and shaders that have grown too large (docs/render.md)
export SIMRUN_SHADERS=$TMP/shaders SIMRUN_LAUNCH_SERVICES=$TMP/launch-services
simrun run --detach --headless --mute $APPS/Hello.app > /dev/null || fail "launch"
builds=($SIMRUN_SHADERS/*(N:t))
(( $#builds == 1 )) || fail "the shaders of a runtime have no folder of their own"
simrun stop
mkdir -p $SIMRUN_SHADERS/{10A100,mine} $SIMRUN_LAUNCH_SERVICES/{10A100,$builds}-0123abcd
mkfile -n 501m $SIMRUN_SHADERS/$builds/functions200.data
simrun run --detach --headless --mute $APPS/Hello.app > /dev/null || fail "launch"
old=($SIMRUN_SHADERS/10A100 $SIMRUN_LAUNCH_SERVICES/10A100-0123abcd $SIMRUN_SHADERS/$builds/functions200.data)
for i in {1..100}; do left=($^old(N)); (( $#left )) || break; sleep 0.1; done
(( $#left )) && fail "not deleted: $left"
[[ -d $SIMRUN_SHADERS/mine && -d $SIMRUN_LAUNCH_SERVICES/$builds-0123abcd ]] || fail "deleted what is still good"
echo ok
