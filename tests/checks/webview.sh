#!/bin/zsh -f
# check: covers=src/sim/shims/app/webkit/,src/sim/common/types.m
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
start() { skyroom run --headless --detach -p $PROFILE $APPS/WebTest.app > $TMP/run && until_so told 'JavaScript ran' || fail "the page didn't load: $(< $TMP/run)"; }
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
skyroom quit WebTest -p $PROFILE
until_so gone $page || fail "the page's process outlived the app"
