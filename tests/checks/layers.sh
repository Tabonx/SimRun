#!/bin/zsh -f
# check: timeout=180
# check: covers=src/host/skyroomd/inspector/layer,src/host/skyroomd/session/layerstream,src/host/skyroom/inspect.m,src/host/skyroomd/server/screen.m,src/sim/shims/app/script/inspect.m,src/sim/shims/app/script/platform.m,src/host/skyroomd/server/inspector.m
# What one picks on an app's screen in the inspector's Layers tab (inspect.md): the layer that draws something there, also under
# a clear window over everything and on a blur or a glass; and the accessibility elements there, covered ones too.
fail() { print -r -- "FAIL $1"; exit 1 }
first() {   # <app> <locator> <what the first layer there is> [<how far across, 0.5>] [<the elements there, a pattern>]
  local at=$(skyroom eval $1 -p $PROFILE "const f = await $2.boundingBox(); return [f.x + f.width * ${4:-0.5}, f.y + f.height / 2].join()")
  local there=$(skyroom inspect $1 -p $PROFILE --at $at)
  local elements=${there#*$'\nAccessibility elements at '}
  [[ ${there%%$'\n'*} == *$3* && $elements != $there && $elements == *${~5}* ]] || fail "at $2 in $1 ($at), not $3 and ${5:-an element} but"$'\n'$there
}

for app in Hello SUI Showcase Overlays; do
  skyroom run --detach --headless --mute -p $PROFILE $APPS/$app.app >/dev/null || exit 1
  skyroom eval $app -p $PROFILE "
    let found = 0;
    for (const { ref, visibleFrame: f } of await app.ax.elements()) {
      const there = await app.ax.at(f.x + f.width / 2, f.y + f.height / 2), [first] = there;
      const box = await new Function('app', 'return ' + first.locator)(app).boundingBox();
      expect(box).toEqual(first.frame);
      expect(there.some(e => e.ref === ref)).toBe(true);
      found += first.ref === ref;
    }
    expect(found).toBeGreaterThan(1);
    expect(await app.ax.at(-1, -1)).toEqual([]);" || fail "the elements of $app"
done

first Hello "app.getByRole('button').first()" UILabel
first SUI "app.getByText('Row 1', { exact: true })" CGDrawingLayer 0.1
skyroom eval Overlays -p $PROFILE "await app.getByRole('button', { name: 'Bare window' }).tap(); await app.waitForIdle()" || exit 1
first Overlays "app.getByRole('button', { name: 'Alert', exact: true })" CGDrawingLayer 0.1
skyroom inspect Overlays -p $PROFILE --at 200,300 | grep -q UIWindowLayer || fail "the clear layers can't be reached"

button() print -r -- "app.getByRole('button', { name: '$1', exact: true })"
text() print -r -- "app.getByText('$1', { exact: true })"
open() {   # <button of the first page>, tapped after a new start
  skyroom quit Overlays -p $PROFILE >/dev/null
  skyroom run --detach --headless --mute -p $PROFILE $APPS/Overlays.app >/dev/null || exit 1
  skyroom eval Overlays -p $PROFILE "const b = $(button $1); await app.scrollTo(b); await b.tap(); await app.waitForIdle()" || exit 1
}
open Surfaces
first Overlays "$(text 'Blur text')" UILabel
first Overlays "$(button 'Blur button')" UILabel 0.2
first Overlays "$(button 'Blur button')" bg=#0088FFFF 0.05
first Overlays "$(text 'Behind 1')" BackdropView
first Overlays "$(button Card)" bg=#0088FFFF 0.6
first Overlays "$(button Under)" bg=#0088FFFF 0.5 "button “Under”*button “Card”"
first Overlays "$(text Badge)" UILabel
first Overlays "$(text Material)" CGDrawingLayer
first Overlays "$(text Surfaces)" UILabel
for name in "Party 🎉" Slanted Čas; do
  first Overlays "$(text $name)" CGDrawingLayer 0.5 "text “$name”*button “Line "
done
if [[ $(skyroom eval Overlays -p $PROFILE "return $(button 'Swift glass').count()") == 1 ]]; then
  first Overlays "$(button 'Swift glass')" CGDrawingLayer
  first Overlays "$(button 'Swift glass')" glassBackground 0.06
  first Overlays "$(button 'Glass button')" UILabel 0.2
  first Overlays "$(text 'On glass')" CGDrawingLayer
fi
skyroom inspect Overlays -p $PROFILE --at 140,390 --json | python3 -c 'import json, sys
found = json.load(sys.stdin)
assert [e["name"] for e in found["elements"]] == ["Under", "Behind 7", "Card"] and found["layers"][0]["screen"] == {"x": 40, "y": 360, "width": 300, "height": 90}, found' || fail "the elements as JSON"
[[ $(skyroom inspect Overlays -p $PROFILE --at 5000,300) == "No accessibility element is at 5000, 300." ]] || fail "something is outside the screen"

open Popover
first Overlays "$(button 'Popover button')" CGDrawingLayer
open Menu
skyroom eval Overlays -p $PROFILE "await app.waitForTimeout(3000)"   # UIKit hides its glass while it opens
first Overlays "$(button Copy)" Backdrop

skyroom inspect Overlays -p $PROFILE --at 200 2>/dev/null && fail "a point without a y"
print ok
