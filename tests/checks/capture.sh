#!/bin/zsh -f
# check: own-server parts=compare,states,retry timeout=240 slow=states,retry
# check: covers=src/host/skyroom/capture/,src/host/skyroom/diff covers=states:src/host/skyroom/capture/ covers=retry:src/host/skyroom/capture/
# skyroom capture (docs/capture.md): the matrix, states that fail, what differs from an earlier capture, and what is left.
fail() { echo "FAIL $1"; cat $TMP/out; exit 1; }
capture() { skyroom capture "$@" > $TMP/out 2>&1; }
cd $TMP
cat > states.js <<'JS'
const increment = () => app.getByRole('button', { name: 'Increment' }).tap();
({
  first: {},
  counted: { run: async () => { await increment(); console.log('once') } },
  missing: { waitFor: 'Nowhere' },
})
JS
if [[ ${PART:-compare} == compare ]]; then
capture -o one -f <(cat states.js) --only first --only counted --set appearance=light,dark -d 'iPhone SE (3rd generation)' $APPS/SUI.app || fail "capture"
for name in first counted; do
  for look in light dark; do
    [[ $(sips -g pixelWidth one/$name-$look.png) == *": 750" ]] || fail "$name-$look.png"
  done
done
[[ -s one/skyroom-capture.html ]] || fail "no gallery"
[[ -s one/sheet.png ]] || fail "no sheet"
grep -q 'button "Count: 1, Increment"' one/counted-dark.txt || fail "the text of a screen"
grep -q once $TMP/out || fail "what a state logs"

capture -o two -f states.js --only first --set appearance=dark,light -d 'iPhone SE (3rd generation)' --against one $APPS/SUI.app || fail "differs from itself"
[[ -e two/first-dark-diff.png ]] && fail "a picture of no difference"
sed 's/first: {}/first: increment/' states.js > other.js
capture -o two -f other.js --only first --set appearance=dark,light -d 'iPhone SE (3rd generation)' --against one $APPS/SUI.app && fail "exit status for a difference"
grep -q -- '- button "Count: 0, Increment"' $TMP/out && grep -q 'the picture changed at ' $TMP/out && [[ -s two/first-dark-diff.png ]] || fail "what differs"
grep -q 'first-dark-diff.png' two/skyroom-capture.html || fail "comparison page"

capture --json -o absent --against nowhere $APPS/SUI.app
(( $? == 2 )) && [[ ! -e absent ]] && ! grep -q '"page"' $TMP/out || fail "missing earlier capture"
cp two/skyroom-capture.html saved.html
capture -o two --against absent $APPS/SUI.app
(( $? == 2 )) && cmp -s saved.html two/skyroom-capture.html || fail "missing comparison replaced a finished page"

mkdir -p blocked/skyroom-capture.html
echo keep > blocked/skyroom-capture.html/file
capture --json -o blocked $APPS/SUI.app || fail "page write failure affected capture"
[[ -s blocked/screen.png && -s blocked/skyroom-capture.html/file ]] && ! grep -q '"page"' $TMP/out || fail "unwritable page"

refused() {
  echo "$1" > names.js
  capture -o refused -f names.js $APPS/SUI.app
  (( $? == 2 )) && [[ ! -e refused ]] && grep -qF -- "$2" $TMP/out || fail "states $1"
}
refused "({ 'Sign in': {}, 'Sign-in': {} })" '"Sign in" and "Sign-in" would both be saved as Sign-in.png'
refused "({ Home: {}, home: {} })" '"Home" and "home" would both be saved as home.png'
refused "({ 'Caf\\u00e9': {}, 'Cafe\\u0301': {} })" 'would both be saved as'
refused "({ a: {}, 'a failed': {} })" '"a" and "a failed" would both be saved as a-failed.png'
refused "({ sheet: {} })" '"sheet" would be saved as sheet.png'
refused "({ 'Sheet 2': {} })" '"Sheet 2" would be saved as Sheet-2.png'
refused "({ '!': {} })" 'has no letter or digit'
capture -o refused --record $TMP/flow.har $APPS/SUI.app
(( $? == 2 )) && [[ ! -e refused && ! -e flow.har ]] && grep -q -- "capture with --replay" $TMP/out || fail "--record"
capture -o refused --record $TMP/flow.har --replay $TMP/flow.har $APPS/SUI.app
(( $? == 2 )) && grep -q "a capture doesn't record" $TMP/out || fail "--record with --replay"
NETWORK_RECORD=$TMP/flow.har capture -o refused $APPS/SUI.app
(( $? == 2 )) && [[ ! -e refused && ! -e flow.har ]] || fail "NETWORK_RECORD"

mkdir kept
touch kept/sheet-1-details.png kept/sheet-1.png
NETWORK_RECORD= capture -o kept -d 'iPhone 17 Pro' -d 'iPhone 17 Pro' --set appearance=dark,dark $APPS/SUI.app || fail "the same device and value twice"
[[ $(cd kept; echo *dark*) == "iPhone-17-Pro-dark.png iPhone-17-Pro-dark.txt" ]] || fail "the names of what was given twice: $(ls kept)"
[[ -e kept/sheet-1-details.png && ! -e kept/sheet-1.png ]] || fail "what is a sheet of an earlier capture"
fi
if [[ ${PART:-states} == states ]]; then

echo '({ array: "return []", object: { run: "return {}" } })' > returns.js
capture -o returns -f returns.js $APPS/SUI.app || fail "a state that returns"
for name in array object; do
  [[ -s returns/$name.png && -s returns/$name.txt ]] || fail "missing snapshot for $name"
done
[[ $(skyroom profiles $APPS/SUI.app) != *capture-* ]] || fail "left a capture profile"

capture -o three -f states.js --only missing --timeout 20 $APPS/SUI.app && fail "exit status for a state that failed"
grep -q "missing-failed.png" $TMP/out && [[ -s three/missing-failed.png ]] || fail "the screen of a state that failed"
capture -o three --only first $APPS/SUI.app
(( $? == 2 )) && grep -q -- "--only goes with -f" $TMP/out || fail "--only without states"
echo '{ "a": { "tap": "x" } }' > wrong.json
capture -o three -f wrong.json $APPS/SUI.app
(( $? == 2 )) && grep -q "there is no tap, only args" $TMP/out || fail "a wrong state"
fi
[[ ${PART:-retry} == retry ]] || exit 0

cat > once.js <<'JS'
({ first: async () => {
  const defaults = objc.send('NSUserDefaults', 'standardUserDefaults');
  if (!objc.send(defaults, 'boolForKey:', 'ran')) {
    await app.getByRole('button', { name: 'Increment' }).tap();
  }
  objc.send(defaults, 'setBool:forKey:', true, 'ran');
} })
JS
capture -o plain -f states.js --only first $APPS/SUI.app || fail "capture"
capture -o again -f once.js --against plain $APPS/SUI.app && fail "the second try had the data of the first"
echo '</script><img src=x>' >> plain/first.txt
capture --json -o text -f states.js --only first --against plain $APPS/SUI.app && fail "text change"
[[ $(plutil -extract page raw $TMP/out) == "${PWD:A}/text/skyroom-capture.html" ]] || fail "page path"
grep -Fq '\u003c' text/skyroom-capture.html && ! grep -Eq '<img src=x>|first-diff.png' text/skyroom-capture.html || fail "text without a picture change"

skyroom run --detach --headless -p signed-in $APPS/SUI.app > /dev/null
skyroom eval SUI "objc.send(objc.send('NSUserDefaults', 'standardUserDefaults'), 'setObject:forKey:', 'me', 'user')"
skyroom quit SUI
echo "export default { a: async () => console.log(String(objc.send(objc.send('NSUserDefaults', 'standardUserDefaults'), 'stringForKey:', 'user'))) }" > user.js
capture -o four -f user.js -p signed-in $APPS/SUI.app && grep -q me $TMP/out || fail "the data of a profile"
capture -o none -f user.js -p signed-out $APPS/SUI.app
grep -q 'no profile "signed-out". It has:.* signed-in\. Without -p' $TMP/out || fail "a profile there is not: $(cat $TMP/out)"
[[ $(skyroom profiles $APPS/SUI.app) == *": signed-in (used "*" ago)" ]] || fail "left: $(skyroom profiles $APPS/SUI.app)"

echo "({ a: async () => { await sleep(60000) } })" > slow.js
skyroom capture -o five -f slow.js -p signed-in $APPS/SUI.app &
until skyroom list | grep -q SUI; do kill -0 $! || fail "ended early"; sleep 0.2; done
kill -9 $!
wait $!
for i in {1..50}; do skyroom list | grep -q SUI || break; sleep 0.2; done
skyroom list | grep -q SUI && fail "an app outlives the capture that was killed"
skyroom profiles delete $APPS/SUI.app 'capture-*' > $TMP/out 2>&1 && [[ $(skyroom profiles $APPS/SUI.app) == *": signed-in (used "*" ago)" ]] || fail "left by a killed capture: $(skyroom profiles $APPS/SUI.app)"

cat > wait.js <<'JS'
({ first: async () => {
  console.log('user ' + String(objc.send(objc.send('NSUserDefaults', 'standardUserDefaults'), 'stringForKey:', 'user')));
  await app.getByRole('button', { name: 'Increment' }).tap();
  await sleep(4000);
} })
JS
without() {   # a profile that goes away during the first try
  skyroom capture -o $1 -f wait.js -p signed-in --against plain $APPS/SUI.app > $TMP/out 2>&1 &
  until skyroom list | grep -q SUI; do kill -0 $! || fail "ended early"; sleep 0.1; done
  skyroom profiles delete $APPS/SUI.app 'capture-*' > $TMP/refused 2>&1 && fail "deleted what a capture needs"
  grep -q "running in capture-.*-1, capture-.*-seed: " $TMP/refused || { cat $TMP/refused; fail "deleted the copy that a second try needs"; }
  rm -r $SKYROOM_DATA/Containers/Data/Profiles/dev.cyan.sui/$~2 || fail "delete $2"
  wait $!
  (( $? == 1 )) && [[ -s $1/first.png ]] || fail "a capture without $2"
}
without seedless 'capture-*-seed'
grep -q "user me" $TMP/out && grep -q "not taken once more: " $TMP/out && grep -q "1 changed" $TMP/out || fail "a second try without its data"
without sourceless signed-in
grep -q "user me" $TMP/out && ! grep -q "not taken once more" $TMP/out || fail "the second try had other data"
[[ $(skyroom profiles $APPS/SUI.app) != *capture-* ]] || fail "left: $(skyroom profiles $APPS/SUI.app)"
echo ok
