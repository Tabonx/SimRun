#!/bin/zsh -f
# check: covers=src/host/skyroomd/isolation/,src/host/simbox/,src/sim/shims/app/tcc/,src/sim/shims/tccd/
# `skyroom run --sandbox` keeps an app out of the Mac's files and other apps' data (docs/reference.md).
fail() { echo "FAIL $1"; cat $TMP/out; exit 1; }
try() { FILES=${(j:|:)@} skyroom run -p $PROFILE $sandbox $TESTS/filetest > $TMP/out 2>&1 || fail "filetest"; }
is() { grep -qxF -- "$1 $2" $TMP/out || fail "$1 isn't \"$2\" ${sandbox:-without --sandbox}"; }

other=$SKYROOM_DATA/Containers/Data/Application/com.example.other/Documents
mkdir -p $other && echo secret > $other/secret && echo secret > $TMP/secret
user_home=$(dscl . -read /Users/$(id -un) NFSHomeDirectory | cut -d' ' -f2)
forbidden=(read=$TMP/secret write=$TMP/new read=$other/secret write=$other/new list=$user_home write=$user_home/.skyroom-check list=/Users/Shared kill=$$ connect=$SKYROOMD_SOCKET)
allowed=(write=~/Documents/mine read=~/Documents/mine write=~/tmp/mine write=/dev/null)
allowed=(${allowed/\~/\~})

# without it, an app reaches what it is kept from below (all but the write to the home folder, which isn't tried)
sandbox=()
try ${forbidden:#write=$user_home/*}
for f in ${forbidden:#write=$user_home/*}; do is $f ok; done
rm $TMP/new $other/new

sandbox=--sandbox
try $forbidden $allowed
for f in $forbidden; do is $f "Operation not permitted"; done
for f in $allowed; do is $f ok; done
[[ ! -e $TMP/new && ! -e $other/new && ! -e $user_home/.skyroom-check ]] || fail "a file was written"

# a file named on the command line can be read; app groups and the keychain work
FILES="read=$TMP/secret" skyroom run -p $PROFILE --sandbox $TESTS/filetest $TMP/secret > $TMP/out 2>&1
is read=$TMP/secret ok
for p in default $PROFILE; do
  skyroom run -p $p --sandbox $TESTS/containertest write confined-$$ > $TMP/out 2>&1 || fail "app group"
  skyroom run -p $p --sandbox $TESTS/containertest read confined-$$ > $TMP/out 2>&1 || fail "app group"
done
skyroom run -p $PROFILE --sandbox $TESTS/kctest set someone secret > $TMP/out 2>&1
grep -q "status 0" $TMP/out || fail "keychain"

# files chosen in a picker, one to open and one to save, though the app was started without knowing them
picked() {
  PICKERTEST=$1 skyroom run -p $PROFILE --sandbox $APPS/PickerTest.app > $TMP/out 2>&1 &
  run=$!
  until skyroom pick PickerTest -p $PROFILE $2 2> $TMP/err; do kill -0 $run && [[ $((n++)) -lt 20 ]] || fail "skyroom pick"; sleep 0.2; done
  for i in {1..50}; do grep -q "exists 1" $TMP/out && break; sleep 0.1; done
  skyroom quit PickerTest -p $PROFILE
  wait $run
}
echo "picked text" > $TMP/open.txt
picked open $TMP/open.txt
grep -q "12 bytes" $TMP/out || fail "a picked file can't be read"
picked export $TMP/saved.txt
grep -q "exported by PickerTest" $TMP/saved.txt || fail "a picked place can't be written"

# files that a command names
skyroom run --detach -p $PROFILE --sandbox $APPS/SystemTest.app > $TMP/out 2>&1 || fail "SystemTest"
printf 'BEGIN:VCARD\r\nVERSION:3.0\r\nN:Novak;Eva;;;\r\nFN:Eva Novak\r\nEND:VCARD\r\n' > $TMP/eva.vcf
skyroom addmedia SystemTest -p $PROFILE $TMP/eva.vcf > $TMP/out 2>&1 || fail "addmedia"
skyroom widgets SystemTest -p $PROFILE -o $TMP/widgets --kind colors --family small > $TMP/out 2>&1 || fail "widgets -o"
skyroom store SystemTest -p $PROFILE use $ROOT/tests/system/Products.storekit > $TMP/out 2>&1 || fail "store use"
skyroom quit SystemTest -p $PROFILE

# the HTTP recording that --record writes and --replay reads
cat > $TMP/flow.har <<'HAR'
{"log": {"version": "1.2", "creator": {"name": "check", "version": "1"}, "entries": [
{"request": {"method": "GET", "url": "https://example.com/", "headers": []},
 "response": {"status": 200, "headers": [], "content": {"mimeType": "text/plain", "text": "recorded"}}}
]}}
HAR
skyroom run -p $PROFILE --sandbox --replay $TMP/flow.har $TESTS/nettest > $TMP/out 2>&1
grep -q "HTTP 200, 8 bytes" $TMP/out || fail "a recording can't be replayed"
FILES="write=$TMP/recorded.har" skyroom run -p $PROFILE --sandbox --record $TMP/recorded.har $TESTS/filetest > $TMP/out 2>&1
is write=$TMP/recorded.har ok
echo ok
