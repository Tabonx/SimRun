#!/bin/zsh -f
# check: covers=src/sim/shims/app/webkit/
# WebKit's helper processes run: a page loads and its JavaScript ran.
skyroom run -p $PROFILE $APPS/WebTest.app > $TMP/log 2>&1 &
run=$!
for i in {1..300}; do
  grep -q 'JavaScript ran: Mozilla' $TMP/log && break
  kill -0 $run 2>/dev/null || break
  sleep 0.2
done
skyroom quit WebTest -p $PROFILE
wait $run
cat $TMP/log
grep -q 'JavaScript ran: Mozilla' $TMP/log
