#!/bin/zsh -f
# check: own-server parts=home,customise,capture timeout=400 slow
# check: covers=home:src/sim/shims/app/springboard/look.m,src/sim/shims/app/system/icons.m covers=customise:src/sim/shims/app/springboard/look.m covers=capture:src/host/skyroom/capture/,src/host/skyroomd/session/screenshot.m covers=tests/apps/around/
# The app's icon on SpringBoard's Home Screen (docs/springboard.md): its alternate one, how iOS lets all of them look, and
# skyroom capture --icons.
set -e
cd $TMP
fail() { echo "FAIL $1"; exit 1 }
same() { skyroom diff --exact $1.png $2.png > /dev/null || fail "$1 differs from $2: ${3:-}" }
differ() { skyroom diff --exact $1.png $2.png > /dev/null && fail "$1 looks like $2: ${3:-}"; true }
launch() { skyroom run --detach -p $1 --set springboard=on --set home-wallpaper=#AFAEB3 $APPS/Around.app }
icon='const icon = async path => {
  const { x, y, width } = (await springboard.getByRole("element", { name: "Around", exact: true }).info({ timeout: 60000 })).frame;
  await app.waitForIdle({ quiet: 700, timeout: 10000 });
  await app.screenshot({ path, clip: { x, y, width, height: width } });
};'

if [[ ${PART:-home} == home ]]; then
launch $PROFILE
skyroom eval Around --timeout 200 "$icon
  await system.background();
  await icon('cake.png');
  await system.foreground();
  await app.getByRole('button', { name: 'icon-night', exact: true }).tap();
  await expect(springboard.getByText('You have changed the icon for “Around”.')).toBeVisible({ timeout: 60000 });
  await expect(app.getByText('icon Night')).not.toBeVisible();
  await springboard.getByRole('button', { name: 'OK' }).tap();
  await expect(app.getByText('icon Night')).toBeVisible();
  await system.background();
  await icon('night.png');"
skyroom quit Around

launch $PROFILE
skyroom eval Around --timeout 200 "$icon
  expect(objc.send(objc.send('UIApplication', 'sharedApplication'), 'alternateIconName')).toBe('Night');
  await system.background();
  await icon('relaunched.png');
  for (const appearance of ['light', 'dark']) {
    for (const look of ['default', 'dark', 'dark-auto', 'clear', 'clear-light', 'clear-dark', 'tinted', 'tinted-light', 'tinted-dark']) {
      await app.set({ appearance, 'home-icons': look });
      await icon(look + '-' + appearance + '.png');
    }
  }
  await app.set({ 'home-tint': '#FF9500' });
  await icon('orange.png');
  await app.set({ 'home-icons': 'default', 'home-tint': 'default', appearance: 'light', 'home-wallpaper': 'default' });
  await icon('black.png');
  await app.set({ 'home-wallpaper': '$PWD/night.png' });
  await icon('pictured.png');"
skyroom quit Around
skyroom run --detach -p $PROFILE-other --set springboard=on --set home-wallpaper=#AFAEB3 $APPS/Around.app
skyroom eval Around "$icon
  await system.background();
  await icon('other.png')"
skyroom quit Around

cp night.png gone.png
skyroom run --detach -p $PROFILE-other --set home-wallpaper=$PWD/gone.png --set springboard=on $APPS/Around.app
rm gone.png
skyroom eval Around "await system.background(); await springboard.getByRole('element', { name: 'Around', exact: true }).waitFor({ timeout: 60000 })" ||
  fail "a wallpaper that is gone"
skyroom quit Around

differ cake night "the alternate icon"
differ cake relaunched "the choice lasts"
same relaunched default-light
same cake other "another profile has its own"
same default-light default-dark "iOS keeps the default look in dark mode"
for look in clear tinted; do
  same $look-light $look-light-light "$look follows the appearance"
  same $look-dark $look-dark-dark "$look follows the appearance"
  same $look-light-light $look-light-dark "a fixed look"
  differ $look-light $look-dark
done
same dark-auto-light default-light
same dark-auto-dark dark-dark
looks=(default dark clear-light clear-dark tinted-light tinted-dark)
for i in {1..5}; do differ $looks[i]-light $looks[i+1]-light; done
differ tinted-dark-dark orange "the tint"
differ black night "the wallpaper"
differ black pictured "a picture as the wallpaper"

for setting in home-wallpaper=nowhere.png home-wallpaper=/etc/hosts home-tint=orange home-tint=#FF950 home-icons=light; do
  skyroom run --detach --set $setting $APPS/SUI.app 2>&1 | grep -q "${setting%%=*} can't be ${setting#*=}; it is " || fail "$setting"
done
fi

if [[ ${PART:-customise} == customise ]]; then
launch $PROFILE
skyroom eval Around --timeout 200 "
  const button = name => springboard.getByRole('button', { name, exact: true }).last();
  const customise = async (...choices) => {
    await app.longPress(200, 560, { duration: 1500 });
    await button('Edit').tap();
    await springboard.getByRole('button', { name: /^Customi[sz]e/ }).tap();
    for (const choice of choices) {
      await button(choice).tap();
    }
    await app.waitForIdle();
    await app.tap(200, 250);
    await expect(button('Tinted')).not.toBeVisible();
    await app.waitForIdle();
    const { springboard: _, 'home-wallpaper': __, ...set } = app.settings();
    return JSON.stringify(set);
  };
  await system.background();
  expect(await customise('Dark')).toBe('{\"home-icons\":\"dark\"}');
  expect(await customise('Clear', 'Light')).toBe('{\"home-icons\":\"clear-light\"}');
  expect(await customise('Tinted', 'Dark')).toBe('{\"home-icons\":\"tinted-dark\"}');
  expect(await customise(/^Use case colou?r$/)).toMatch(/^{(?=.*\"home-tint\":\"#[0-9A-F]{6}\")(?=.*\"home-icons\":\"tinted-dark\")/);
  expect(await customise(/^Use wallpaper colou?r$/)).toBe('{\"home-icons\":\"tinted-dark\"}');
  expect(await customise('Large app icons', 'Default')).toBe('{\"home-icon-size\":\"large\"}');"
skyroom quit Around
fi

[[ ${PART:-capture} == capture ]] || exit 0
skyroom capture --icons -o one $APPS/Around.app > out || { cat out; fail "capture --icons" }
names=(one/(Cake|Night)*.png(:t))
[[ $names == "Cake-clear-dark.png Cake-clear-light.png Cake-dark.png Cake-default.png Cake-tinted-dark.png Cake-tinted-light.png Night-clear-dark.png Night-clear-light.png Night-dark.png Night-default.png Night-tinted-dark.png Night-tinted-light.png" ]] || fail "the pictures: $names"
[[ -s one/sheet.png && -s one/skyroom-capture.html ]] || fail "the sheet and the page"
differ one/Cake-default one/Night-default
skyroom capture --icons -o two --against one $APPS/Around.app -do notifications > out || { cat out; fail "dimmed by an alert" }
cp -R $APPS/Around.app .
plutil -replace CFBundleIcons.CFBundleAlternateIcons.Night.CFBundleIconName -string Cake Around.app/Info.plist
codesign -f -s - Around.app 2> /dev/null
skyroom capture --icons -o two --against one Around.app > out && fail "exit status for a changed icon"
[[ $(print two/*-diff.png(:t)) == "Night-clear-dark-diff.png Night-clear-light-diff.png Night-dark-diff.png Night-default-diff.png Night-tinted-dark-diff.png Night-tinted-light-diff.png" ]] || { cat out; fail "what changed: $(print two/*-diff.png)" }

plutil -replace CFBundleIcons.CFBundleAlternateIcons.Night.CFBundleIconName -string Night Around.app/Info.plist
plutil -insert CFBundleIcons~ipad -json "$(plutil -extract CFBundleIcons json -o - Around.app/Info.plist)" Around.app/Info.plist
plutil -replace CFBundleIcons -json '{ "CFBundlePrimaryIcon": { "CFBundleIconFiles": [ "Cake60x60" ] } }' Around.app/Info.plist
codesign -f -s - Around.app 2> /dev/null
skyroom capture --icons -o pad -d 'iPad mini (A17 Pro)' Around.app > out || { cat out; fail "icons for an iPad only" }
differ pad/Cake-default pad/Night-default
differ pad/Cake-default pad/Cake-dark

refused() {
  skyroom capture -o refused --icons "$@" > out 2>&1 && fail "$*"
  [[ ! -e refused ]] || fail "$* left a folder"
}
refused $APPS/SUI.app
grep -q "SUI.app has no icon" out || fail "an app without an icon: $(<out)"
echo '({ a: {} })' > states.js
refused -f states.js $APPS/Around.app
refused --set home-icons=dark $APPS/Around.app
refused --set springboard=on $APPS/Around.app
