#!/bin/zsh -f
# check: slow
# check: covers=src/sim/shims/widgets/,src/sim/shims/runningboardd/,src/sim/shims/linkd/,src/sim/shims/app/system/widgets.m
# Two profiles of an app side by side: each Home Screen has the widget of its own profile, and the extension its app's groups
# (docs/springboard.md).
set -e
widget() {   # profile, cakes, what is done first
  skyroom eval Around -p $1 --timeout 120 "
    const button = name => springboard.getByRole('button', { name });
    await system.background();
    $3
    for (const text of ['Cakes: $2', 'Shared: $2 and $2']) {
      await expect(springboard.getByText(text, { exact: true })).toBeVisible({ timeout: 20000 });
    }
    const group = objc.send(objc.send('NSUserDefaults', 'alloc'), 'initWithSuiteName:', 'group.com.tabonx.skyroom.around');
    expect(Number(objc.send(group, 'integerForKey:', 'cakes'))).toBe($2);
  "
}
add="await springboard.getByRole('element', { name: 'Around', exact: true }).longPress({ timeout: 60000 }); await button('Small widget').tap()"
bake="await button('Bake').tap()"

skyroom run --detach -p $PROFILE-1 --set springboard=on $APPS/Around.app
widget $PROFILE-1 0 $add
widget $PROFILE-1 1 $bake
skyroom run --detach -p $PROFILE-2 --set springboard=on $APPS/Around.app
widget $PROFILE-2 0 $add
widget $PROFILE-2 1 $bake
if [[ $RUNTIME_VERSION != 26.* ]]; then   # docs/springboard.md, Not supported
  widget $PROFILE-1 2 $bake
  widget $PROFILE-2 1
  widget $PROFILE-1 2
fi
