# check: min=27.3
# check: covers=src/sim/simshell/,src/sim/shims/app/scenes/,src/sim/shims/app/render/,src/sim/shims/app/keyboard/,src/sim/shims/app/statusbar/,src/sim/shims/xctest/,tests/apps/fold/
# What an iPhone Duo tells an app, as the Simulator tells it, and the app when it is folded.
app=(Fold -p $PROFILE)
facts() { skyroom eval $app 'await app.getByTestId("facts").innerText()'; }
expect() {
  local got=$(facts) want=${2//$'\n'/ }
  [[ $got == *$want* ]] || { echo "FAIL $1\nexpected $want\ngot      $got"; exit 1; }
}
skyroom run --detach --headless --mute -p $PROFILE -d "iPhone Duo" $APPS/Fold.app || exit 1
expect closed "scene 0 0 466 678
main screen 0 0 466 678
screens 1
classes compact regular
safe area 0 0 34 84
status bar 0 0 466 2
hinge closed 0
covered 400 29 37 37
covered 382 0 84 174"
corners=$(skyroom eval $app '
  const scene = objc.send(objc.send(objc.send("UIApplication", "sharedApplication"), "windows")[0], "windowScene");
  return objc.send(objc.send(scene, "valueForKeyPath:", "_effectiveSettings.cornerRadiusConfiguration"), "description");')
[[ $corners == *"topLeft: 8"*"top right: 59"* ]] || { echo "FAIL corners: $corners"; exit 1; }
skyroom set $app orientation=landscape-left
expect "closed, turned" "classes compact compact
safe area 0 84 34 0
status bar 0 0 0 0
hinge closed 0
covered 29 29 37 37
covered 0 0 84 82"
[[ -z $(skyroom logs $app -n 1000 | grep -F '[simshell]') ]] || { echo "FAIL SpringBoard didn't answer"; exit 1; }
skyroom quit $app
skyroom run --detach --headless --mute -p $PROFILE -d "iPhone Duo" $APPS/Fold.app --no-status-bar || exit 1
expect "without a status bar" "covered 382 0 84 82"
skyroom quit $app

shows() {
  skyroom screenshot $app -o $TMP/screen.png > /dev/null || exit 1
  local got=$(sips -g pixelWidth -g pixelHeight $TMP/screen.png | awk '/pixel/ { printf "%s ", $2 }')
  [[ $got == "$2 " ]] || { echo "FAIL $1: a picture of $got"; exit 1; }
}
events() {
  local got=$(skyroom eval $app 'await app.getByTestId("events").innerText()')
  [[ $got == $2 ]] || { echo "FAIL events, $1\nexpected $2\ngot      $got"; exit 1; }
}
skyroom run --detach --headless --mute -p $PROFILE -d "iPhone Duo" $APPS/Fold.app || exit 1
skyroom set $app posture=partially-open
shows "half open" "2853 2007"
expect "half open" "scene 0 0 951 669
main screen 0 0 466 678
screens 2
classes regular regular
safe area 0 0 34 84
status bar 0 0 951 2
hinge partially open 130
covered 677 21 58 37 inactive
covered 867 0 84 124
fold 456 0 40 669"
skyroom set $app posture=open
expect open "hinge fully open 180
covered 677 21 58 37 inactive
covered 867 0 84 124
fold 456 0 40 669 inactive"
skyroom set $app orientation=landscape-left
shows "open, turned" "2007 2853"
expect "open, turned" "scene 0 0 669 951
main screen 0 0 466 678
screens 2
classes regular regular
safe area 82 0 34 0
status bar 0 0 669 2
hinge fully open 180
covered 21 216 37 58 inactive
covered 525 0 144 82
fold 0 456 669 40 inactive"
skyroom set $app posture=closed
shows "closed again, turned" "2034 1398"
expect "closed again, turned" "scene 0 0 678 466
main screen 0 0 678 466
screens 1
classes compact compact
safe area 0 84 34 0
status bar 0 0 0 0
hinge closed 0"
skyroom set $app orientation=default
events "one by one" "hinge 0, hinge 130, 951 wide, regular, folds, hinge 180, flat, 669 wide, hinge 0, 678 wide, compact, 466 wide"

skyroom eval $app '
  const alert = app.getByRole("button", { name: "Alert" }), ok = app.getByRole("button", { name: "OK" });
  const facts = app.getByTestId("facts");
  await app.set({ posture: "open" });
  expect((await app.screen()).width).toBe(951);
  expect((await alert.boundingBox()).x).toBeGreaterThan(466);
  await alert.tap();
  await app.set({ posture: "closed" });
  await ok.tap();
  await expect(facts).toContainText("status bar 0 0 466 2");

  await app.getByRole("button", { name: "Sheet" }).tap();
  await app.set({ posture: "partially-open" });
  await expect(alert).toBeHidden();
  await app.swipe(200, 20, 200, 600);
  await expect(alert).toBeVisible();

  await Promise.all(["closed", "open", "closed", "open"].map(posture => app.set({ posture })));
  await expect(facts).toContainText("scene 0 0 951 669");

  const { x, y } = await alert.boundingBox();
  await Promise.all([app.longPress(x + 20, y + 10, { duration: 800 }), sleep(200).then(() => app.set({ posture: "closed" }))]);
  await expect(facts).toContainText("scene 0 0 466 678");
  if (await ok.count()) {
    await ok.tap();
  }

  await app.set({ keyboard: "software" });
  const field = app.getByRole("textbox");
  await field.tap();
  for (const posture of ["open", "closed"]) {
    await app.getByRole("key", { name: "a", exact: true }).tap();
    await app.set({ posture });
  }
  await app.getByRole("key", { name: "b", exact: true }).tap();
  await expect(field).toHaveValue("aab");' || exit 1
keys() { skyroom eval $app "await app.screenshot({ path: '$TMP/$1.png', clip: { x: 0, y: 450, width: 466, height: 200 } })" || exit 1 }
keys up
skyroom set $app keyboard=default
keys down
skyroom diff $TMP/up.png $TMP/down.png > /dev/null && { echo "FAIL the keyboard isn't drawn on the cover again"; exit 1; }
skyroom quit $app

for clock in manual jump; do
  SIMFB_CHECK=1 skyroom run --detach --headless --mute -p $PROFILE -d "iPhone Duo" --clock $clock --set posture=partially-open $APPS/Fold.app || exit 1
  shows "launched half open, clock $clock" "2853 2007"
  skyroom set $app posture=closed
  skyroom set $app posture=open
  events "clock $clock" "hinge 130, folds, hinge 0, flat, 466 wide, compact, hinge 180, 951 wide, regular"
  skyroom relaunch $app || exit 1
  expect "relaunched, clock $clock" "hinge partially open 130"
  skyroom quit $app
done

refuses() {
  local reason=$1
  shift
  "$@" > $TMP/refused 2>&1 && { echo "FAIL not refused: $*"; exit 1; }
  grep -qF -- "$reason" $TMP/refused || { echo "FAIL $*: $(<$TMP/refused)"; exit 1; }
}
duo=(run --detach --headless --mute -p $PROFILE -d "iPhone Duo")
refuses "it is closed, partially-open, open or default" skyroom $duo --set posture=half $APPS/Fold.app
refuses 'run the app with -d "iPhone Duo"' skyroom run --detach --headless --mute -p $PROFILE -d "iPhone 17" --set posture=open $APPS/Hello.app
refuses "has to be closed" skyroom $duo --set posture=open --set springboard=on $APPS/Fold.app
skyroom $duo --set springboard=on $APPS/Fold.app || exit 1
refuses "has to be closed" skyroom set $app posture=open
skyroom background $app
skyroom eval $app 'await expect(springboard.getByRole("element", { name: "Fold" })).toBeVisible({ timeout: 20000 })' || exit 1
skyroom quit $app
only=()
for t in SUIUITests/{testHinge,testHingeStaysBehindTheHomeScreen,testSpringBoardIsThereOnlyOnTheCover} SpringBoardTests/{testHingeStaysWhileAnAlertIsUp,testHingeMovesAnAppThatWasBehindAnother}; do
  only+=(--only $t)
done
skyroom test -p $PROFILE -d "iPhone Duo" $only $ROOT/build/xctest/SUI.xctestrun
