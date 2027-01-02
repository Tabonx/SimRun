#!/bin/zsh -f
# check: slow timeout=240
# check: covers=src/sim/shims/widgets/,src/sim/shims/runningboardd/,src/sim/shims/linkd/,src/sim/shims/app/system/widgets.m,tests/apps/around/
# Two profiles of an app side by side: each Home Screen has the widget of its own profile, and the extension its app's groups
# (docs/springboard.md). Beside another app its button still works.
set -e
widget() {   # profile, cakes, what is done first, app
  skyroom eval ${4:-Around} -p $1 --timeout 120 "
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
skyroom eval Around -p $PROFILE-2 "await springboard.snapshot(); await sleep(2000)"   # SpringBoard is there before the Home Screen
widget $PROFILE-2 0 $add
widget $PROFILE-2 1 $bake
if [[ $RUNTIME_VERSION != 26.* ]]; then   # docs/springboard.md, Not supported
  widget $PROFILE-1 2 $bake
  widget $PROFILE-2 1
  widget $PROFILE-1 2

  cp -Rc $APPS/Around.app $TMP/Other.app
  for bundle in $TMP/Other.app/PlugIns/AroundWidgets.appex $TMP/Other.app; do
    id=$(plutil -extract CFBundleIdentifier raw $bundle/Info.plist)
    plutil -replace CFBundleIdentifier -string ${id/around/other} $bundle/Info.plist
    codesign -f -s - $bundle 2> /dev/null
  done
  skyroom run --detach -p $PROFILE-3 --set springboard=on $TMP/Other.app
  widget $PROFILE-3 0 $add com.tabonx.skyroom.other
  # an app that is new on the device can turn the page
  widget $PROFILE-1 3 "if (!await button('Bake').count()) { await app.swipe(60, 400, 340, 400, { duration: 200 }) }; $bake"
fi
