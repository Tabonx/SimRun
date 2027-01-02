# check: min=27.3
# check: covers=src/sim/simshell/,src/sim/shims/app/scenes/shell.,tests/apps/fold/
# What an iPhone Duo tells an app, as the Simulator tells it.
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
