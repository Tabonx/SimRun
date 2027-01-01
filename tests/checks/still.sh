#!/bin/zsh -f
# check: own-server timeout=300 slow
# check: covers=src/host/skyroomd/session/framecopy,src/sim/simfb/,src/sim/shims/app/render/
# check: covers=include/protocol.h,src/sim/shims/app/textinput/
# A screen that is still keeps one surface in memory, and shows the right picture when it changes again.
fail() { echo "FAIL $1"; exit 1; }
resident() {
  vmmap $server 2>/dev/null | awk '/SurfaceID.*BGRA/ && $5 ~ /M$/ {n++} END {print n + 0}'
}
wait_until_still() {
  for i in {1..40}; do
    (( $(resident) <= 1 )) && return
    sleep 0.5
  done
  fail "$(resident) surfaces of a still screen are in memory"
}
same() {
  skyroom screenshot SUI -p $PROFILE -o $TMP/$1.png > /dev/null || fail "screenshot"
  skyroom diff --exact $TMP/first.png $TMP/$1.png || fail "$1: the picture differs"
}
log=$(SIMFB_CHECK=1 skyroom run -p $PROFILE --detach --json $APPS/SUI.app | python3 -c 'import json, sys; print(json.load(sys.stdin)["log"])') || fail "launch"
server=$(skyroom status --json | python3 -c 'import json, sys; print(json.load(sys.stdin)["pid"])')
skyroom set SUI -p $PROFILE time=9:41 > /dev/null || fail "status bar"   # its clock changes the screen every minute
skyroom eval SUI -p $PROFILE 'await app.waitForIdle({ quiet: 700 })' || fail "idle"
skyroom screenshot SUI -p $PROFILE -o $TMP/first.png > /dev/null || fail "screenshot"
echo "$(resident) surfaces after the launch"
for round in 1 2; do
  wait_until_still
  waited=$(skyroom eval SUI -p $PROFILE 'const start = Date.now(); await app.waitForIdle({ resume: true }); return Date.now() - start') || fail "wait"
  [[ -n $waited ]] && (( waited < 90 )) || fail "the redraw counts as a change: ${waited} ms until the screen is idle"
  same still-$round
  skyroom eval SUI -p $PROFILE '
    for (const button of ["Increment", "Decrement", "Increment", "Decrement"]) {
      await app.getByTestId(button).tap()
      await app.waitForIdle()
    }' || fail "tap"
  same changed-$round
done
grep "stale samples" $log && fail "CA drew into a framebuffer that had lost the rest of the picture"
echo "$(resident) surfaces after a change"

skyroom quit SUI -p $PROFILE > /dev/null
skyroom run -p $PROFILE --detach $APPS/KeyboardTest.app -focus plain > /dev/null || fail "launch"
skyroom eval KeyboardTest -p $PROFILE 'await expect(app.getByTestId("plain")).toBeFocused(); await app.waitForIdle()' || fail "focus"
wait_until_still
echo "$(resident) surfaces with a caret"
