#!/bin/zsh -f
# check: alone
# --snapshot of a screen that stands still doesn't wait the 100 ms again that the last one waited (docs/scripting.md).
zmodload zsh/datetime
simrun run --detach --headless --mute -p $PROFILE $APPS/SUI.app || exit 1
simrun eval SUI -p $PROFILE --snapshot 'await app.getByRole("button", { name: "Increment" }).tap()' | grep -q 'Count: 1' || exit 1
best=9
for i in {1..20}; do
  start=$EPOCHREALTIME
  simrun eval SUI -p $PROFILE --snapshot '' | grep -q 'Count: 1' || exit 1
  took=$((EPOCHREALTIME - start))
  (( took < best )) && best=$took
done
print "the quickest took $best s"
simrun quit SUI -p $PROFILE
(( best < 0.09 ))
