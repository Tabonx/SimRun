#!/bin/zsh
# compare.sh — runs an app in SkyRoom and in a Simulator with the same settings, takes a screenshot of each once the
# screen stands still, and prints where they differ (skyroom diff --exact). Exits 0 if they don't, 1 if they do, 2 if it can't tell.
#
#   tests/fidelity/compare.sh [-d <device type>] [-r <runtime build>] [-s <key>=<value>]... [-i <x,y,w,h>]...
#                             [-o <folder>] [-k] <App.app> [<app argument>...]
#
# -s takes what skyroom set does; the time is 9:41 unless it is set. -i leaves a rectangle (points) out. The folder
# (default build/fidelity) gets skyroom.png, simulator.png and diff.png. The Simulator is one of its own, called
# skyroom-fidelity <checkout> <device type> <build>; -k keeps it for the next comparison, else it is deleted. SkyRoom runs through
# tools/sandbox. Needs `make core` and `make build/tests/turn`.
cd "${0:A:h}/../.." || exit 2
device="iPhone 18 Pro" build= out=build/fidelity keep= settings=(time=9:41) ignore=()
while getopts d:r:s:i:o:k option; do
  case $option in
    d) device=$OPTARG ;;
    r) build=$OPTARG ;;
    s) settings+=("$OPTARG") ;;
    i) ignore+=(--ignore "$OPTARG") ;;
    o) out=$OPTARG ;;
    k) keep=1 ;;
    *) exit 2 ;;
  esac
done
shift $((OPTIND - 1))
app=$1
[[ -d $app ]] || { echo "compare: no app at ${app:-<none>}" >&2; exit 2; }
shift
fail() { echo "compare: $*" >&2; exit 2; }

runtime=$(xcrun simctl list runtimes -j | /usr/bin/python3 -Ic '
import json, sys
runtimes = [r for r in json.load(sys.stdin)["runtimes"] if r["isAvailable"] and ".iOS-" in r["identifier"]]
wanted = [r for r in runtimes if sys.argv[1] in ("", r["buildversion"], r["version"])
          and any(d["name"] == sys.argv[2] for d in r["supportedDeviceTypes"])]
print(*(wanted[-1]["identifier"], wanted[-1]["buildversion"]) if wanted else "")' "$build" "$device")
read -r runtime build <<<$runtime
[[ -n $build ]] || fail "no such iOS runtime for $device"
name="skyroom-fidelity ${PWD:t} $device $build"
[[ " $settings " == *\ (locale|layout-direction)=* ]] && { name+=" language"; keep=; }   # one to spoil: it is for the whole device
sim=$(xcrun simctl list devices | grep -F "    $name (" | grep -oE '[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}' | head -1)
[[ -n $sim ]] || sim=$(xcrun simctl create "$name" "$device" "$runtime") || fail "can't make a Simulator"
bundle=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")
profile=fidelity-$$
mkdir -p "$out"
rm -f "${out:?}"/{skyroom,simulator,diff}.png
cleanup() {
  [[ -n $pid ]] && tools/sandbox quit $pid >/dev/null 2>&1
  xcrun simctl terminate $sim $bundle >/dev/null 2>&1
  [[ -n $keep ]] || { xcrun simctl shutdown $sim; xcrun simctl delete $sim; } >/dev/null 2>&1
}
trap cleanup EXIT

# until two screenshots two seconds apart are the same, or for 40 s (an animation that never ends)
settled() {
  local shot=$1 i
  shift
  for i in {1..20}; do
    sleep 2
    "$@" "$shot.new" >/dev/null 2>&1 || continue
    cmp -s "$shot" "$shot.new" && { mv "$shot.new" "$shot"; return 0; }
    mv "$shot.new" "$shot"
  done
  [[ -f $shot ]] && echo "compare: ${shot:t} never stood still" >&2
  [[ -f $shot ]]
}
skyroom_shot() { tools/sandbox screenshot $pid -o "$1"; }
simulator_shot() { xcrun simctl io $sim screenshot --type=png --display=1 "$1"; }

set_simulator() {
  local key=$1 value=$2 bar= accessibility= on=false
  [[ $value == on ]] && on=true
  case $key in
    appearance) xcrun simctl ui $sim appearance ${value/default/light} || return 1 ;;
    text-size)
      local sizes=(medium large extra-large extra-extra-large extra-extra-extra-large)
      [[ $value == accessibility[1-5] ]] && value=accessibility-${sizes[${value#accessibility}]}
      xcrun simctl ui $sim content_size ${value/default/large} || return 1 ;;
    increase-contrast) xcrun simctl ui $sim increase_contrast ${${on/true/enabled}/false/disabled} ;;
    orientation) xcrun simctl spawn $sim $PWD/build/tests/turn ${value/default/portrait} || return 1 ;;
    reduce-motion) accessibility=ReduceMotionEnabled ;;
    reduce-transparency) accessibility=EnhancedBackgroundContrastEnabled ;;
    bold-text) accessibility=EnhancedTextLegibilityEnabled ;;
    button-shapes) accessibility=ButtonShapesEnabled ;;
    on-off-labels) accessibility=IncreaseButtonLegibilityEnabled ;;
    differentiate-without-color) accessibility=DifferentiateWithoutColor ;;
    locale)
      xcrun simctl spawn $sim defaults write -g AppleLanguages -array "${value//_/-}"
      xcrun simctl spawn $sim defaults write -g AppleLocale "${value//-/_}"
      restart=1 ;;
    layout-direction)
      xcrun simctl spawn $sim defaults write -g AppleTextDirection -bool ${${value/rtl/true}/ltr/false}
      xcrun simctl spawn $sim defaults write -g NSForceRightToLeftWritingDirection -bool ${${value/rtl/true}/ltr/false}
      restart=1 ;;
    time) bar=--time ;;
    data-network) bar=--dataNetwork ;;
    wifi-mode) bar=--wifiMode ;;
    wifi-bars) bar=--wifiBars ;;
    cellular-mode) bar=--cellularMode ;;
    cellular-bars) bar=--cellularBars ;;
    operator-name) bar=--operatorName ;;
    battery-state) bar=--batteryState ;;
    battery-level) bar=--batteryLevel ;;
    keyboard) [[ $value == software ]] || return 1 ;;   # booted without a window it has no hardware keyboard
    *) fail "the Simulator has no $key" ;;
  esac
  [[ -z $bar ]] || status_bar+=($bar "$value")
  [[ -z $accessibility ]] || xcrun simctl spawn $sim defaults write com.apple.Accessibility $accessibility -bool $on
}

xcrun simctl boot $sim 2>/dev/null
xcrun simctl bootstatus $sim >/dev/null || fail "the Simulator didn't boot"
# an iPad's apps full screen, as SkyRoom shows them, not in windows
for key in SBMedusaMultitaskingEnabled SBChamoisWindowingEnabled; do
  xcrun simctl spawn $sim defaults write com.apple.springboard $key -bool false
done
xcrun simctl spawn $sim defaults write com.apple.keyboard.preferences DidShowContinuousPathIntroduction -bool true   # its tip
xcrun simctl status_bar $sim clear
status_bar=() restart=
for setting in {appearance,text-size,increase-contrast,orientation,reduce-motion,reduce-transparency,bold-text,button-shapes,on-off-labels,differentiate-without-color}=default "${settings[@]}"; do
  set_simulator "${setting%%=*}" "${setting#*=}" || fail "the Simulator doesn't take $setting"
done
[[ -z $restart ]] || { xcrun simctl shutdown $sim; xcrun simctl boot $sim; xcrun simctl bootstatus $sim >/dev/null; }
xcrun simctl status_bar $sim override "${status_bar[@]}" || fail "the Simulator doesn't take $settings"   # one alone resets others
xcrun simctl install $sim "$app" || fail "can't install $app in the Simulator"
xcrun simctl launch --terminate-running-process $sim $bundle "$@" >/dev/null || fail "$app doesn't start in the Simulator"

sets=()
for setting in "${settings[@]}"; do sets+=(--set "$setting"); done
tools/sandbox run --headless --mute -r $build -d "$device" -p $profile "${sets[@]}" "$app" "$@" >"$out/skyroom.log" 2>&1 &
for i in {1..60}; do
  pid=$(tools/sandbox list | awk -v p=$profile '$0 ~ p {print $1}')
  [[ -n $pid ]] && break
  sleep 0.5
done
[[ -n $pid ]] || fail "$app doesn't start in SkyRoom: see $out/skyroom.log"

settled "$out/simulator.png" simulator_shot || fail "no screenshot of the Simulator"
settled "$out/skyroom.png" skyroom_shot || fail "no screenshot of SkyRoom"
read -r width height <<<$(tools/sandbox eval $pid 'const s = app.screen(); return [s.width, s.height].join(" ")')
for x in 0 $((width - 1.4)); do   # the Simulator leaves a few dark pixels in one corner
  for y in 0 $((height - 1.4)); do ignore+=(--ignore $x,$y,1.4,1.4); done
done
echo "${app:t} on $device, $build ${settings[2,-1]}"
tools/sandbox diff --exact "${ignore[@]}" -o "$out/diff.png" "$out/simulator.png" "$out/skyroom.png"
