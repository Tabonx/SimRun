#!/bin/zsh -f
# check: covers=src/sim/shims/app/render/pace
# check: covers=src/sim/simfb/
# Without anyone watching, fewer frames are drawn, and the app doesn't notice (src/sim/shims/app/render/pace.m).
fail() { echo "FAIL $1"; skyroom quit RepeatTest -p $PROFILE >/dev/null; exit 1; }
race() { skyroom eval RepeatTest -p $PROFILE "$@" 'await app.getByText("Race").tap(); await expect(app.getByTestId("race")).toContainText("frames"); return (await app.getByTestId("race").text()).match(/(\d+) frames/)[1]' 2>&1; }
drawn() { skyroom logs RepeatTest -p $PROFILE -n 100000 | grep -c AddSurface; }

SIMFB_VERBOSE=1 skyroom run --detach --headless --mute -p $PROFILE $APPS/RepeatTest.app || exit 1
race >/dev/null   # the first one also loads what scripts need
before=$(drawn)
ticks=$(race)
unwatched=$(( $(drawn) - before ))
(( ticks > 70 )) || fail "the app's display link ran $ticks times in 1.4 s"
(( unwatched > 10 && unwatched < 45 )) || fail "$unwatched frames of a 1.4 s animation that nobody watches"

before=$(drawn)
race --sheet $TMP/sheet.png >/dev/null
watched=$(( $(drawn) - before ))
(( watched > 70 )) || fail "$watched frames of a 1.4 s animation being filmed"
skyroom quit RepeatTest -p $PROFILE
echo "$ticks ticks, $unwatched frames unwatched, $watched filmed"
