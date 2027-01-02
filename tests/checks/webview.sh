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
