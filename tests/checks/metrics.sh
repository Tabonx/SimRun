# check: min=26.0
# check: covers=src/host/skyroomd/device/,src/sim/simshell/,src/sim/shims/app/statusbar/
# The device's safe areas are SpringBoard's own, on a device where UIKit's defaults differ from them.
skyroom run --detach --headless --mute -p $PROFILE -d "iPad Pro 11-inch (M5)" $APPS/SUI.app || exit 1
insets=$(skyroom eval SUI -p $PROFILE '
  const window = objc.send(objc.send("UIApplication", "sharedApplication"), "windows")[0];
  return objc.send(objc.send(window, "valueForKey:", "safeAreaInsets"), "description");')
questions=$(skyroom logs SUI -p $PROFILE -n 1000 | grep -F '[simshell]')
skyroom quit SUI -p $PROFILE
echo "insets: $insets"
[[ -z $questions ]] || { echo "SpringBoard didn't answer: $questions"; exit 1; }
[[ $insets == *"{32, 0, 25, 0}"* ]] || { echo "expected {32, 0, 25, 0}"; exit 1; }
