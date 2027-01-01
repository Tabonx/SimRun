#!/bin/zsh -f
# check: any-runtime macos
# check: covers=src/mac/panels.m,src/host/skyroomd/sim2host/docpickerhost,src/host/skyroomd/isolation/,src/host/skyroomd/server/screen.m,src/host/skyroomd/server/run.m,tests/apps/mactest/
# The panels of a macOS app that open and save files choose what skyroom pick and run --pick name (docs/docpicker.md), also in the user's
# home, where the app writes nothing else.
# check: covers=src/mac/input.m
fail() { echo "FAIL $1"; cat $TMP/out; exit 1; }
home=~/Library/Caches/skyroom-panels-$$ guarded=$SKYROOM_DATA/guarded/$PROFILE
mkdir -p $home/v1.0 $home/notes $guarded
trap 'skyroom quit MacTest -p $PROFILE 2> /dev/null; rm -rf $home $guarded' EXIT
start() { skyroom run --detach --headless --mute -p $PROFILE $@ $APPS/MacTest.app > $TMP/out 2>&1 || fail "launch"; }
does() {   # <window> <button> [<what the app says then>]
  skyroom eval MacTest -p $PROFILE "objc.send('Probe', 'openWindow:', '$1'); await app.getByRole('button', { name: '$2' }).tap();
    ${3:+await expect(app.getByTestId('$1' == 'input' ? 'did' : '$1.did')).toHaveText('$3')}" > $TMP/out 2>&1 || fail "$2${3:+, which says $3}"
}
says() { skyroom eval MacTest -p $PROFILE "await expect(app.getByTestId('did')).toHaveText('$1')" > $TMP/out 2>&1 || fail "it doesn't say $1"; }
picks() { skyroom pick MacTest -p $PROFILE $@ > $TMP/out 2>&1 || fail "pick $*"; }

print -n one > $home/notes/one.txt; print -n two > $home/notes/two.txt; print -n "<svg/>" > $home/v1.0/other.svg
print -n secret > $guarded/secret.txt
start
does input Open
picks; grep -q "takes one file of type public.plain-text" $TMP/out || fail "what the panel takes"
skyroom pick MacTest -p $PROFILE $home/v1.0/other.svg > $TMP/out 2>&1 && fail "picks another type"
grep -q "isn't of a type the picker takes" $TMP/out || fail "why not another type"
picks $home/notes/one.txt; says "opened 1 one.txt: one"
does input Save
picks; grep -q 'saves "Notes 7:8.png"' $TMP/out || fail "what the panel saves"
picks $home/v1.0; says "saved 1 Notes 7:8.png image true text true beside false"
[[ $(<$home/v1.0/Notes\ 7:8.png) == saved ]] || fail "the saved file"
[[ $(ls -A $home/v1.0) == $'Notes 7:8.png\nother.svg' ]] || fail "what is beside the saved file"
does input Open; picks --cancel; says "opened 0"
skyroom pick MacTest -p $PROFILE $home/notes/one.txt --timeout 10 > $TMP/picked 2>&1 & waits=$!
does input Open "opened 1 one.txt: one"
wait $waits || { cat $TMP/picked; fail "a pick before the panel"; }
does input Save; picks /; says "saved 1 Notes 7:8.png image false text false beside false"
skyroom eval MacTest -p $PROFILE "objc.send(objc.send('NSFileManager', 'defaultManager'), 'createFileAtPath:contents:attributes:', '$home/unchosen', null, null)" > $TMP/out 2>&1
[[ ! -e $home/unchosen ]] && grep -q false $TMP/out || fail "writes in the home after / was chosen"
does covered Abandon
picks; grep -q 'saves "Untitled.txt"' $TMP/out || fail "the panel after those that the app took away"
picks $home/v1.0; says "closed 0, modal -1001, orphan 0, sheet -1000, last 1 Untitled.txt"
does covered Withdraw withdrew
does covered Interrupt
skyroom eval MacTest -p $PROFILE "await expect(app.getByRole('button', { name: 'OK' })).toBeVisible()" > $TMP/out 2>&1 || fail "an alert above the panel"
picks $home/notes/one.txt
skyroom eval MacTest -p $PROFILE "await app.getByRole('button', { name: 'OK' }).tap()" > $TMP/out 2>&1 || fail "close the alert"
says "interrupted 1 one.txt"
does input Open
skyroom quit MacTest -p $PROFILE

ln -s $guarded/secret.txt $home/v1.0/linked.txt

start --pick $home/notes/one.txt --pick $home/notes/two.txt --pick $home/v1.0
does input Open "opened 1 one.txt: one"
does input Save "saved 1 Notes 7:8 2.png image true text true beside false"
does covered Import "imported one.txt true, two.txt true, other.svg true"
does covered Document "document Untitled.txt true"
[[ $(<$home/v1.0/Untitled.txt) == "a note" ]] || fail "the document"
does covered Publish "exported Exported.txt"
[[ $(<$home/v1.0/Exported.txt) == exported ]] || fail "the exported file"
echo ok
