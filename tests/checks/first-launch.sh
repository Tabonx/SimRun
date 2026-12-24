#!/bin/zsh -f
# check: own-server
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
echo ok
