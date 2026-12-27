#!/bin/zsh -f
# check: timeout=180
# What one picks on an app's screen in the inspector's Layers tab (inspect.md): the layer that draws something there, also under
# a clear window over everything and on a blur or a glass, and the accessibility element there that nothing covers.
fail() { print -r -- "FAIL $1"; exit 1 }
first() {   # <app> <locator> <what the first layer there is> [<how far across, 0.5>] [<which element>]
  local at=$(simrun eval $1 -p $PROFILE "const f = await $2.boundingBox(); return [f.x + f.width * ${4:-0.5}, f.y + f.height / 2].join()")
  local layers=$(simrun inspect $1 -p $PROFILE --at $at)
  local element=none
  if [[ $layers == element:* ]]; then
    element=${layers%%$'\n'*} layers=${layers#*$'\n'}
  fi
  [[ ${layers%%$'\n'*} == *$3* && $element == *${~5}* ]] || fail "at $2 in $1 ($at), not $3 of ${5:-any element} but $element and:"$'\n'$layers
}

for app in Hello SUI Showcase Overlays; do
  simrun run --detach --headless --mute -p $PROFILE $APPS/$app.app >/dev/null || exit 1
  simrun eval $app -p $PROFILE "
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
simrun eval Overlays -p $PROFILE "await app.getByRole('button', { name: 'Bare window' }).tap(); await app.waitForIdle()" || exit 1
first Overlays "app.getByRole('button', { name: 'Alert', exact: true })" CGDrawingLayer 0.1
simrun inspect Overlays -p $PROFILE --at 200,300 | grep -q UIWindowLayer || fail "the clear layers can't be reached"

button() print -r -- "app.getByRole('button', { name: '$1', exact: true })"
text() print -r -- "app.getByText('$1', { exact: true })"
open() {   # <button of the first page>, tapped after a new start
  simrun quit Overlays -p $PROFILE >/dev/null
  simrun run --detach --headless --mute -p $PROFILE $APPS/Overlays.app >/dev/null || exit 1
  simrun eval Overlays -p $PROFILE "const b = $(button $1); await app.scrollTo(b); await b.tap(); await app.waitForIdle()" || exit 1
}
open Surfaces
first Overlays "$(text 'Blur text')" UILabel 0.5 "Blur text"
first Overlays "$(button 'Blur button')" UILabel 0.2 "Blur button"
first Overlays "$(button 'Blur button')" bg=#0088FFFF 0.05 "Blur button"
first Overlays "$(text 'Behind 1')" BackdropView 0.5 none
first Overlays "$(button Card)" bg=#0088FFFF 0.6 Card
first Overlays "$(button Under)" bg=#0088FFFF 0.5 Card
first Overlays "$(text Badge)" UILabel 0.5 Badge
first Overlays "$(text Material)" CGDrawingLayer 0.5 Material
first Overlays "$(text Surfaces)" UILabel 0.5 Surfaces
for name in Poster "Poster on gray"; do
  first Overlays "$(button $name)" ImageLayer 0.5 $name
done
for name in "Hidden poster" "Hidden poster on gray"; do
  first Overlays "$(button $name)" bg=#000000FF 0.5 Player
done
if [[ $(simrun eval Overlays -p $PROFILE "return $(button 'Swift glass').count()") == 1 ]]; then
  first Overlays "$(button 'Swift glass')" CGDrawingLayer 0.5 "Swift glass"
  first Overlays "$(button 'Swift glass')" glassBackground 0.06 "Swift glass"
  first Overlays "$(button 'Glass button')" UILabel 0.2 "Glass button"
  first Overlays "$(text 'On glass')" CGDrawingLayer 0.5 "On glass"
fi

open Banner
first Overlays "$(text 'Small text')" CGDrawingLayer 0.5 "(none|*Banner)"
open Popover
first Overlays "$(button 'Popover button')" CGDrawingLayer 0.5 "Popover button"
open Menu
simrun eval Overlays -p $PROFILE "await app.waitForTimeout(3000)"   # UIKit hides its glass while it opens
first Overlays "$(button Copy)" Backdrop 0.5 doc.on.doc

simrun inspect Overlays -p $PROFILE --at 200 2>/dev/null && fail "a point without a y"
print ok
