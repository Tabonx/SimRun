#!/bin/zsh -f
# check: covers=src/sim/shims/app/script/js/snapshot.js,src/sim/shims/app/script/ui.m,src/host/skyroom/eval.m
# --snapshot of a screen that stands still doesn't wait the 100 ms again that the last one waited (docs/scripting.md).
# After an input it waits for what the app shows a moment later.
zmodload zsh/datetime
skyroom run --detach --headless --mute -p $PROFILE $APPS/SUI.app || exit 1
skyroom eval SUI -p $PROFILE --snapshot 'await app.getByRole("button", { name: "Increment" }).tap()' | grep -q 'Count: 1' || exit 1
best=9
for i in {1..20}; do
  start=$EPOCHREALTIME
  skyroom eval SUI -p $PROFILE --snapshot '' | grep -q 'Count: 1' || exit 1
  took=$((EPOCHREALTIME - start))
  (( took < best )) && best=$took
done
print "the quickest took $best s"
skyroom quit SUI -p $PROFILE
(( best < 0.09 )) || exit 1

skyroom run --detach --headless --mute -p $PROFILE $APPS/Overlays.app || exit 1
skyroom eval Overlays -p $PROFILE 'const moving = app.getByRole("button", { name: "Moving" }); await app.scrollTo(moving); await moving.tap()' || exit 1
for i in {1..10}; do
  screen=$(skyroom eval Overlays -p $PROFILE --snapshot 'await app.getByRole("button", { name: "After 250" }).tap()')
  sleep 0.5
  after=$(skyroom eval Overlays -p $PROFILE 'return app.getByTestId("moving").text()')
  took=${${after#answered after }% ms}
  (( took < 275 )) && break   # else the Mac was busy, and the app late
done
skyroom quit Overlays -p $PROFILE
[[ $screen == *"answered after"* ]] || { print "the snapshot came before: $after"; exit 1 }
