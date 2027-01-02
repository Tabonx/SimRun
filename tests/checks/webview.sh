#!/bin/zsh -f
# check: own-server
# check: covers=src/sim/shims/app/webkit/,src/sim/shims/app/system/lifecycle.m,src/sim/common/types.m,src/host/skyroomd/session/session.m,src/host/skyroomd/server/state.m
# WebKit's helper processes run: a page loads and its JavaScript ran, also the page in a file with its script beside it.
loads() {  # the text that the page shows, arguments of the app
  skyroom run -p $PROFILE $APPS/WebTest.app ${@:2} > $TMP/log 2>&1 &
  local run=$!
  for i in {1..300}; do
    grep -qE "$1|failure:" $TMP/log && break
    kill -0 $run 2>/dev/null || break
    sleep 0.2
  done
  skyroom quit WebTest -p $PROFILE
  wait $run
  cat $TMP/log
  grep -q "$1" $TMP/log
}
loads 'JavaScript ran: Mozilla' || exit 1
print "<body><script src=page.js></script></body>" > $TMP/page.html
print "document.body.textContent = 'The script beside the page ran'" > $TMP/page.js
loads 'The script beside the page ran' file://$TMP/page.html

# The page's process is a fork of a template, so not the app's child: the app hears of its end, and it ends with the app.
fail() { print -u2 "$1"; exit 1; }
until_so() { for i in {1..300}; do "$@" && return; sleep 0.1; done; return 1 }
told() { skyroom logs WebTest -p $PROFILE | grep -q "$1" }
page() {
  skyroom eval WebTest -p $PROFILE "
    const app = objc.send('UIApplication', 'sharedApplication');
    const web = objc.send(objc.send(objc.send(app, 'keyWindow'), 'rootViewController'), 'web');
    console.log(objc.send(web, '_webProcessIdentifier'));"
}
gone() { ! kill -0 $1 2>/dev/null }
start() { skyroom run --headless --detach -p $PROFILE $@ $APPS/WebTest.app > $TMP/run && until_so told 'JavaScript ran' || fail "the page didn't load: $(< $TMP/run)"; }
start
page=$(page)
[[ $(ps -o command= -p $(ps -o ppid= -p $page)) == "skyroom: ready to launch com.apple.WebKit.WebContent"* ]] || fail "no fork of a template: $page"
kill -KILL $page
until_so told 'web content process terminated' || fail "the app didn't hear of the end of the page's process"
skyroom quit WebTest -p $PROFILE
start
page=$(page)

# `state save` stops it with the app, so that their files fit together. Many files make that take a while.
many=($SKYROOM_DATA/Containers/Data/Profiles/dev.cyan.webtest/$~PROFILE/tmp)
mkdir $many/many || fail "no container: $many"
for ((i = 0; i < 20000; i++)); do : > $many/many/$i; done
skyroom state save WebTest check-webview -p $PROFILE > $TMP/save 2>&1 & save=$!
stopped() { [[ $(ps -o stat= -p $page) == T* ]] }
until [[ -n ${was_stopped:-} ]] || ! kill -0 $save 2>/dev/null; do stopped && was_stopped=1; done
wait $save || fail "save: $(< $TMP/save)"
[[ -n ${was_stopped:-} ]] || fail "the page's process went on while the state was saved"
stopped && fail "the page's process is still stopped"
skyroom state delete WebTest check-webview -p $PROFILE > /dev/null
rm -r $many/many

# A suspended app's page stands still too, and draws again each way back. Stopped, its process doesn't see that the app has ended.
shows() {  # a color: the page turns to it, and then a point on the screen is it
  skyroom eval WebTest -p $PROFILE "await web.evaluate(c => { document.body.style.background = c; }, '$1')" > /dev/null \
    && skyroom screenshot --scale 1 --clip 200,500,1,1 WebTest -p $PROFILE $TMP/page.png > /dev/null \
    && sips -s format bmp $TMP/page.png --out $TMP/page.bmp > /dev/null \
    && python3 -c 'import sys; b, g, r = open(sys.argv[1], "rb").read()[54:57]; sys.exit((r > 150, g > 150) != (sys.argv[2] == "red", sys.argv[2] == "lime"))' $TMP/page.bmp $1
}
suspended() {
  skyroom $1 WebTest -p $PROFILE && until_so stopped || fail "the page's process goes on in an app that is suspended ($1)"
}
suspended background
skyroom foreground WebTest -p $PROFILE
shows red || fail "the page doesn't draw in the foreground again"
suspended lock
skyroom unlock WebTest -p $PROFILE
shows lime || fail "the page doesn't draw once the app is unlocked"
suspended background
skyroom eval WebTest -p $PROFILE "expect(await web.evaluate(() => 6 * 7)).toBe(42)" || fail "a script doesn't wake the page's process"
until_so stopped || fail "the page's process goes on after a script"
skyroom quit WebTest -p $PROFILE
until_so gone $page || fail "the page's process outlived an app that was suspended"

# unless the page plays sound in an app that may do so in the background
cp -Rc $APPS/WebTest.app $TMP/Plays.app && plutil -insert UIBackgroundModes -json '["audio"]' $TMP/Plays.app/Info.plist && codesign -fs - $TMP/Plays.app 2> /dev/null || fail "an app with the audio mode"
python3 -c 'import sys, wave; w = wave.open(sys.argv[1], "wb"); w.setparams((1, 2, 8000, 0, "NONE", "")); w.writeframes(bytes(range(200)) * 800)' $TMP/a.wav
print "<body>The page that plays<audio id=a loop src=a.wav></audio></body>" > $TMP/plays.html
skyroom run --headless --mute --detach -p $PROFILE $TMP/Plays.app file://$TMP/plays.html > $TMP/run && until_so told 'The page that plays' || fail "the page that plays didn't load: $(< $TMP/run)"
page=$(page)
skyroom eval WebTest -p $PROFILE "await web.evaluate(() => document.querySelector('audio').play())" || fail "the page doesn't play"
skyroom background WebTest -p $PROFILE
sleep 8
stopped && fail "a page that plays in the background was stopped"
skyroom eval WebTest -p $PROFILE "await web.evaluate(() => document.querySelector('audio').pause())" || fail "the page doesn't pause"
until_so stopped || fail "the page's process goes on once it plays nothing"
skyroom quit WebTest -p $PROFILE

for confined in "" --sandbox; do
  start $confined
  page=$(page)
  suspended background
  kill -KILL ${$(grep -o "pid [0-9]*" $TMP/run)[2]}
  until_so gone $page || fail "the page's process outlived a suspended app that was killed $confined"
done
start
page=$(page)
skyroom quit WebTest -p $PROFILE
until_so gone $page || fail "the page's process outlived the app"

start
page=$(page)
suspended background
skyroom stop
until_so gone $page || fail "the page's process outlived SkyRoom, which stopped with a suspended app"
