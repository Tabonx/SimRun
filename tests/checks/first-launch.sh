#!/bin/zsh -f
# check: own-server slow
# check: covers=src/sim/simshell/,src/host/skyroomd/device/
# What the first launch on a device works out is kept for every SkyRoom on the Mac (docs/fidelity.md).
fail() { echo "FAIL $1"; cat $TMP/*.log; exit 1; }
export SKYROOM_METRICS=$TMP/metrics
launch() { skyroom run --detach --headless --mute "${@:2}" $APPS/Hello.app > /dev/null || fail "launch"; skyroom logs Hello > $TMP/$1.log; skyroom stop; }

launch first
files=($SKYROOM_METRICS/*(N))
(( $#files == 1 )) || fail "the metrics aren't kept"
grep -q simshell $TMP/first.log && fail "simshell complained"
before=$(stat -f '%i %m' $files)
export SKYROOM_DATA=$TMP/other-data
launch second --sandbox
[[ $(stat -f '%i %m' $files) == $before ]] || fail "worked out again for another data directory"
grep -q "simshell" $TMP/second.log && fail "a confined app can't read them"
rm $files
launch third --sandbox
[[ -e $files[1] ]] || fail "a confined app can't keep them"

# The folders of runtimes that are gone go, and shaders that have grown too large (docs/render.md)
export SKYROOM_SHADERS=$TMP/shaders SKYROOM_LAUNCH_SERVICES=$TMP/launch-services
skyroom run --detach --headless --mute $APPS/Hello.app > /dev/null || fail "launch"
builds=($SKYROOM_SHADERS/*(N:t))
(( $#builds == 1 )) || fail "the shaders of a runtime have no folder of their own"
skyroom stop
mkdir -p $SKYROOM_SHADERS/{10A100,mine} $SKYROOM_LAUNCH_SERVICES/{10A100,$builds}-0123abcd
mkfile -n 501m $SKYROOM_SHADERS/$builds/functions200.data
skyroom run --detach --headless --mute $APPS/Hello.app > /dev/null || fail "launch"
old=($SKYROOM_SHADERS/10A100 $SKYROOM_LAUNCH_SERVICES/10A100-0123abcd $SKYROOM_SHADERS/$builds/functions200.data)
for i in {1..100}; do left=($^old(N)); (( $#left )) || break; sleep 0.1; done
(( $#left )) && fail "not deleted: $left"
[[ -d $SKYROOM_SHADERS/mine && -d $SKYROOM_LAUNCH_SERVICES/$builds-0123abcd ]] || fail "deleted what is still good"
echo ok
