#!/bin/zsh -f
# check: macos covers=src/host/skyroomd/server/detached.m,src/sim/shims/app/system/oslog.m,src/log/,tests/oslog/,tests/apps/mactest/
# What an app prints is in its log at once, though the log is a file and the app never flushes. What it writes with Logger, os_log
# and NSLog is there too, all of it once.
fail() { echo "FAIL $1"; cat $TMP/out; exit 1; }
once() { (( $(grep -cE -- "$1" $TMP/out) == 1 )) || fail "$2: not one line \"$1\""; }
skyroom run -p $PROFILE $TESTS/oslogtest > $TMP/out 2>&1 || fail "oslogtest"

words() {   # <what ran>
  local before='^[0-9-]+ [0-9:]+\.[0-9]{3} [A-Za-z]+\[[0-9]+:[0-9]+\] '
  for line in "\\[com.example.words:test\\] by os_log: a secret" "\\[com.example.words:test\\] debug: at debug" "\\[com.example.words:test\\] info: at info" \
      "\\[com.example.words:test\\] error: at error" "\\[com.example.words:test\\] fault: at fault" "without a subsystem" \
      "\\[com.example.words:test\\] on two" "\\[com.example.words:test\\] by a description" \
      "\\[com.example.words:test\\] with stderr elsewhere" "by NSLog" "by NSLog with a value" "by CFLog" \
      "Error received in message reply handler: the app's own"; do
    once "$before$line\$" $1
  done
  once "^lines\$" $1
  once "much: ž+ end, then 42\$" $1
  (( $(grep "much: " $TMP/out | wc -c) > 10000 )) || fail "$1: a long message is cut"
}
skyroom run -p $PROFILE $TESTS/oslogtest words > $TMP/out 2>&1 || fail "oslogtest words"
words "an iOS app"

cp -Rc $APPS/MacTest.app $TMP/words.app
xcrun --sdk macosx clang $ROOT/tests/oslog/oslogtest.m -fobjc-arc -framework Foundation -o $TMP/words.app/Contents/MacOS/MacTest || exit 1
skyroom run --headless --mute -p $PROFILE $TMP/words.app words > $TMP/out 2>&1 || fail "a macOS app"
words "a macOS app"

# the services of macOS that an app doesn't get, unless it is asked for all there is
mac() {
  skyroom run --detach --headless --mute -p $PROFILE $APPS/MacTest.app > $TMP/out 2>&1 || fail "launch MacTest"
  skyroom eval MacTest -p $PROFILE "await app.waitForIdle(); objc.send('Probe', 'log:', 'a value')" > $TMP/out 2>&1 || fail "eval"
  skyroom logs MacTest -p $PROFILE > $TMP/out
  told=$(skyroom eval MacTest -p $PROFILE --json "objc.send('Probe', 'complain:', 500)" | jq -c .warnings)
  skyroom quit MacTest -p $PROFILE
  once "by Logger with a value$" "$1"
}
mac "MacTest"
logged='the app logged an error: [com.example.skyroom.mactest:chyby v síti]'
[[ $told == "[\"$logged the cause\",\"$logged it went wrong (500 times)\"]" ]] || fail "what eval tells: $told"
grep -qi "connection invalid" $TMP/out && fail "macOS's complaints"
OS_ACTIVITY_DT_MODE=1 OS_ACTIVITY_MODE=debug mac "MacTest with all there is"
grep -qi "connection invalid" $TMP/out || fail "macOS doesn't complain, so this checked nothing"

skyroom run --detach -p $PROFILE $APPS/NetTest.app || exit 1
trap "skyroom quit NetTest -p $PROFILE" EXIT
skyroom eval NetTest -p $PROFILE "objc.send('Net', 'write:', 3)"
skyroom logs NetTest -p $PROFILE | grep -qx "line 2 of a log that has some words in it"
