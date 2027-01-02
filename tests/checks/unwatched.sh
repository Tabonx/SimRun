#!/bin/zsh -f
# check: covers=src/sim/shims/app/render/pace
# check: covers=src/sim/simfb/
# Without anyone watching, fewer frames are drawn, and the app doesn't notice (src/sim/shims/app/render/pace.m).
fail() { echo "FAIL $1"; skyroom quit RepeatTest -p $PROFILE >/dev/null; exit 1; }
race() { skyroom eval RepeatTest -p $PROFILE "$@" 'await app.getByText("Race").tap(); await expect(app.getByTestId("race")).toContainText("frames"); return (await app.getByTestId("race").text()).match(/(\d+) frames/)[1]' 2>&1; }
# launch [options]
launch() { SIMFB_VERBOSE=1 skyroom run --detach --headless --mute -p $PROFILE "$@" $APPS/RepeatTest.app || exit 1; }
filmed() {
  before=$(drawn)
  race --sheet $TMP/sheet.png >/dev/null
  watched=$(( $(drawn) - before ))
  (( watched > 70 )) || fail "$watched frames of a 1.4 s animation being filmed $1"
}
drawn() { skyroom logs RepeatTest -p $PROFILE -n 100000 | grep -c AddSurface; }

launch --clock jump
race >/dev/null
before=$(drawn)
ticks=$(race)
jumping=$(( $(drawn) - before ))
(( ticks > 70 )) || fail "the app's display link ran $ticks times in 1.4 s on a clock that jumps"
(( jumping > 10 && jumping < 45 )) || fail "$jumping frames of a 1.4 s animation on a clock that jumps"
filmed "on a clock that jumps"

# a clock that stops in the middle of it: the picture is of that moment, also where no frame waited. <ms> [options]: where the box is, and where the picture has it
paused() {
  skyroom eval RepeatTest -p $PROFILE "${@:2}" "app.clock.resume(); await app.waitForIdle();
    const view = objc.send(objc.send(objc.send(objc.send('UIApplication', 'sharedApplication'), 'keyWindow'), 'rootViewController'), 'view');
    const [stack, box] = [...objc.send(view, 'subviews')], race = [...objc.send(stack, 'arrangedSubviews')][2];
    objc.send(race, 'sendActionsForControlEvents:', 64); await sleep($1); app.clock.pause();
    return Math.round(objc.send(objc.send(objc.send(box, 'layer'), 'presentationLayer'), 'frame').x)" 2>&1 | head -1
  sleep 0.3   # a busy Mac shows the last frame late
  skyroom screenshot RepeatTest -p $PROFILE --now --scale 1 --clip 0,640,402,1 -o $TMP/row.png >/dev/null
  sips -s format bmp $TMP/row.png --out $TMP/row.bmp >/dev/null
  python3 -c 'import sys
d = open(sys.argv[1], "rb").read()
at, size = int.from_bytes(d[10:14], "little"), d[28] // 8
print(next(x for x in range(402) if d[at + x * size + 1] < 150))' $TMP/row.bmp
}
for ms in 800 820 840 860; do
  for film in "" --sheet=$TMP/sheet.png; do
    places=($(paused $ms $film))
    (( $#places == 2 && places[1] - places[2] < 2 && places[2] - places[1] < 2 )) || fail "the box is at $places[1], the picture of the paused app has it at $places[2]"
  done
done
skyroom quit RepeatTest -p $PROFILE

launch
race >/dev/null   # the first one also loads what scripts need
before=$(drawn)
ticks=$(race)
unwatched=$(( $(drawn) - before ))
(( ticks > 70 )) || fail "the app's display link ran $ticks times in 1.4 s"
(( unwatched > 10 && unwatched < 45 )) || fail "$unwatched frames of a 1.4 s animation that nobody watches"

filmed
skyroom quit RepeatTest -p $PROFILE
echo "$ticks ticks, $unwatched frames unwatched, $watched filmed, $jumping on a clock that jumps"
