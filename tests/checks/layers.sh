#!/bin/zsh -f
# check: timeout=180
# What one picks on an app's screen in the inspector's Layers tab (inspect.md): the layer that draws something there, also under
# a clear window over everything, and the accessibility element there with a locator that finds it.
fail() { print -r -- "FAIL $1"; exit 1 }
first() {   # <app> <locator> <what the first layer there is> [<how far across, 0.5>]
  local at=$(simrun eval $1 -p $PROFILE "const f = await $2.boundingBox(); return [f.x + f.width * ${4:-0.5}, f.y + f.height / 2].join()")
  local layers=$(simrun inspect $1 -p $PROFILE --at $at)
  [[ ${layers%%$'\n'*} == *$3* ]] || fail "at $2 in $1 ($at), not $3 but:"$'\n'$layers
}

for app in Hello SUI Showcase Overlays; do
  simrun run --detach --headless --mute -p $PROFILE $APPS/$app.app >/dev/null || exit 1
  simrun eval $app -p $PROFILE "
    let found = 0;
    for (const { ref, visibleFrame: f } of await app.ax.elements()) {
      const there = await app.ax.at(f.x + f.width / 2, f.y + f.height / 2);
      const box = await new Function('app', 'return ' + there.locator)(app).boundingBox();
      expect(box).toEqual(there.frame);
      found += there.ref === ref;
    }
    expect(found).toBeGreaterThan(1);
    expect(await app.ax.at(-1, -1)).toBeUndefined();" || fail "the elements of $app"
done

first Hello "app.getByRole('button').first()" UILabel
first SUI "app.getByText('Row 1', { exact: true })" CGDrawingLayer 0.1
simrun eval Overlays -p $PROFILE "await app.getByRole('button', { name: 'Bare window' }).tap(); await app.waitForIdle()" || exit 1
first Overlays "app.getByRole('button', { name: 'Alert', exact: true })" CGDrawingLayer 0.1
simrun inspect Overlays -p $PROFILE --at 200,300 | grep -q UIWindowLayer || fail "the clear layers can't be reached"
simrun inspect Overlays -p $PROFILE --at 200 2>/dev/null && fail "a point without a y"
print ok
