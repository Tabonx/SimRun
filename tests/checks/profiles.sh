#!/bin/zsh -f
# check: own-server env=SIMRUN_PROFILE_IDLE=20
# Deleting profiles, and those only headless runs have used going by themselves (docs/architecture.md, data containers).
fail() { echo "FAIL $1"; tail -20 $SIMRUND_LOG; exit 1; }
start() { simrun run --detach --headless -p $1 $APPS/SUI.app > /dev/null || fail "launch $1"; }
defaults() { simrun eval SUI -p $1 "const d = objc.send('NSUserDefaults', 'standardUserDefaults'); $2"; }
profiles() { simrun profiles $APPS/SUI.app; }
daemon() { ps -axEww -o pid=,command= | grep "SIMRUN_DATA=$SIMRUN_DATA " | awk '$2 ~ /\/cfprefsd$/ || /RuntimeRoot\/usr\/sbin\/cfprefsd/ {print $1; exit}'; }

start kept-running
start again
defaults again "objc.send(d, 'setObject:forKey:', 'old', 'probe')"
simrun profiles delete SUI again && fail "deleted the data of a running app"
simrun quit SUI -p again
start other-1; start other-2
simrun quit SUI -p other-1; simrun quit SUI -p other-2
before=$(daemon)
[[ -n $before ]] || fail "no cfprefsd, so this checked nothing"
simrun profiles delete SUI again 'other-*' || fail "delete"
[[ $(profiles) == *": kept-running" ]] || fail "left: $(profiles)"
[[ $before == $(daemon) ]] || fail "stopped cfprefsd under a running app"
start again
[[ $(defaults again "return String(objc.send(d, 'stringForKey:', 'probe'))") == null ]] || fail "a new profile has a deleted one's preferences"
simrun quit SUI -p again
trash=$SIMRUN_DATA/States/.trash
chmod 555 $trash
simrun profiles delete SUI again 2> $TMP/err && fail "said it deleted what it couldn't"
[[ $(profiles) == *again* ]] || fail "not deleted, but gone: $(profiles)"
simrun state save SUI kept -p again > /dev/null || fail "save"
simrun state delete SUI kept 2> $TMP/err && fail "said it deleted a state it couldn't"
chmod 755 $trash
start again
simrun profiles delete SUI nope 2> $TMP/err && fail "deleted a profile there is not"
grep -q "It has: again, kept-running" $TMP/err || { cat $TMP/err; fail "which profiles there are"; }

simrun quit SUI -p again
mkdir -p $SIMRUN_DATA/Containers/Data/Profiles/dev.cyan.sui/of-the-user
touch -t 202001010000 $SIMRUN_DATA/Containers/Data/Profiles/dev.cyan.sui/of-the-user
for i in {1..120}; do [[ $(profiles) == *again* ]] || break; sleep 0.5; done
[[ $(profiles) == *": kept-running, of-the-user" ]] || fail "after a while: $(profiles)"
echo ok
