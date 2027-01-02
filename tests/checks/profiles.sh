#!/bin/zsh -f
# check: own-server env=SKYROOM_PROFILE_IDLE=20 slow
# check: covers=src/host/skyroomd/server/profiles.m,src/host/skyroomd/apps/appdata
# Deleting profiles, and those only headless runs have used going by themselves (docs/architecture.md, data containers).
fail() { echo "FAIL $1"; tail -20 $SKYROOMD_LOG; exit 1; }
start() { skyroom run --detach --headless -p $1 $APPS/SUI.app > /dev/null || fail "launch $1"; }
defaults() { skyroom eval SUI -p $1 "const d = objc.send('NSUserDefaults', 'standardUserDefaults'); $2"; }
profiles() { skyroom profiles $APPS/SUI.app | sed 's/ (used [^)]* ago)//g'; }
daemon() { ps -axEww -o pid=,command= | grep "SKYROOM_DATA=$SKYROOM_DATA " | awk '$2 ~ /\/cfprefsd$/ || /RuntimeRoot\/usr\/sbin\/cfprefsd/ {print $1; exit}'; }

start kept-running
start again
[[ $(skyroom profiles $APPS/SUI.app) == *": again (used "*" ago), kept-running (used "*" ago)" ]] || fail "when they were used: $(skyroom profiles $APPS/SUI.app)"
defaults again "objc.send(d, 'setObject:forKey:', 'old', 'probe')"
skyroom profiles delete "" again 2> $TMP/err; [[ $? == 2 && $(<$TMP/err) == *"which app?"* ]] || fail "delete of no app: $(<$TMP/err)"
[[ $(skyroom profiles list SUI) == *": again (used "* ]] || fail "profiles list: $(skyroom profiles list SUI 2>&1)"
skyroom profiles delete SUI again && fail "deleted the data of a running app"
skyroom quit SUI -p again
start other-1; start other-2
skyroom quit SUI -p other-1; skyroom quit SUI -p other-2
before=$(daemon)
[[ -n $before ]] || fail "no cfprefsd, so this checked nothing"
skyroom profiles delete SUI again 'other-*' || fail "delete"
[[ $(profiles) == *": kept-running" ]] || fail "left: $(profiles)"
[[ $before == $(daemon) ]] || fail "stopped cfprefsd under a running app"
start again
[[ $(defaults again "return String(objc.send(d, 'stringForKey:', 'probe'))") == null ]] || fail "a new profile has a deleted one's preferences"
skyroom quit SUI -p again
trash=$SKYROOM_DATA/States/.trash
chmod 555 $trash
skyroom profiles delete SUI again 2> $TMP/err && fail "said it deleted what it couldn't"
[[ $(profiles) == *again* ]] || fail "not deleted, but gone: $(profiles)"
skyroom state save SUI kept -p again > /dev/null || fail "save"
[[ $(skyroom state list SUI -p AGAIN) == *" kept "* && -z $(skyroom state list SUI -p other) ]] || fail "the states of a profile: $(skyroom state list SUI)"
skyroom state delete SUI kept 2> $TMP/err && fail "said it deleted a state it couldn't"
chmod 755 $trash
skyroom state delete SUI kept -p other 2> $TMP/err && fail "deleted the state of another profile"
[[ $(< $TMP/err) == *"is from profile again"* ]] || fail "the state of another profile: $(< $TMP/err)"
skyroom state delete SUI kept -p again > /dev/null || fail "delete the state of a profile"
data=$SKYROOM_DATA/Containers/Data
for p in many-1 many-2 many-3; do start $p; skyroom quit SUI -p $p; done
read_only=$data/Profiles/dev.cyan.sui/many-1/Documents/read-only outside=$TMP/outside
mkdir -p $read_only/closed $outside; touch $read_only/file $read_only/closed/file $outside/file
ln -s $outside $read_only/link; ln $outside/file $read_only/same-file
chmod 444 $outside/file; chmod 000 $read_only/closed; chmod 555 $read_only $outside
chflags uchg $data/Profiles/dev.cyan.sui/many-2
skyroom profiles delete SUI 'many-*' 2> $TMP/err && fail "said it deleted all of them"
chflags nouchg $data/Profiles/dev.cyan.sui/many-2
[[ $(grep -o "many-." $TMP/err | sort -u) == many-2 && $(profiles) != *many-[13]* ]] || { cat $TMP/err; fail "one that can't be deleted keeps others: $(profiles)"; }
skyroom profiles delete SUI many-2 || fail "delete it later"
for i in {1..50}; do [[ -n $(ls -A $trash) ]] || break; sleep 0.1; done
[[ -z $(ls -A $trash) ]] || fail "left in the trash: $(find $trash)"
[[ $(stat -f %Lp $outside $outside/file) == $'555\n444' ]] || fail "changed what a deleted profile only links to: $(ls -la $outside)"
chmod 755 $outside

start default; skyroom quit SUI -p default
echo mine > $data/Application/dev.cyan.sui/Documents/mine
empty() { python3 - $APPS/SUI.app <<'P'
import os, plistlib, socket, struct, sys
s = socket.socket(socket.AF_UNIX)
s.connect(os.environ['SKYROOMD_SOCKET'])
data = plistlib.dumps({'action': 'run', 'argv': sys.argv[1:], 'env': [], 'cwd': '/tmp', 'detach': True, 'headless': True, 'data': {}}, fmt=plistlib.FMT_BINARY)
s.sendall(struct.pack('=I', len(data)) + data)
reply = plistlib.loads(s.recv(struct.unpack('=I', s.recv(4, socket.MSG_WAITALL))[0], socket.MSG_WAITALL))
print(reply)
sys.exit('error' in reply)
P
}
chmod 555 $SKYROOM_DATA/States/.new
empty > $TMP/reply && fail "a run says its data is empty, which it couldn't make: $(cat $TMP/reply)"
chmod 755 $SKYROOM_DATA/States/.new
[[ $(cat $data/Application/dev.cyan.sui/Documents/mine) == mine ]] || fail "lost the data"
empty > $TMP/reply || { cat $TMP/reply; fail "a run with empty data"; }
[[ ! -e $data/Application/dev.cyan.sui/Documents/mine ]] || fail "the data isn't empty"
skyroom quit SUI -p default
skyroom profiles delete SUI default || fail "delete the default one"
start again
skyroom profiles delete SUI nope 2> $TMP/err && fail "deleted a profile there is not"
grep -q "It has: again, kept-running" $TMP/err || { cat $TMP/err; fail "which profiles there are"; }

skyroom quit SUI -p again
mkdir -p $SKYROOM_DATA/Containers/Data/Profiles/dev.cyan.sui/of-the-user
touch -t 202001010000 $SKYROOM_DATA/Containers/Data/Profiles/dev.cyan.sui/of-the-user
for i in {1..120}; do [[ $(profiles) == *again* ]] || break; sleep 0.5; done
[[ $(profiles) == *": kept-running, of-the-user" ]] || fail "after a while: $(profiles)"
echo ok
