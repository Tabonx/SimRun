#!/bin/zsh
# all.sh — compare.sh for the test apps on an iPhone with a Dynamic Island, one with a notch, one with a home button and an
# iPad, in both orientations and with some settings. Exits 1 if any screen differs. Takes about 20 minutes, and makes one
# Simulator per device, deleted at the end. Needs `make core`, `make test-apps` and `make test-programs`.
#
#   tests/fidelity/all.sh [<runtime build>]    (default: the newest each device runs)
cd "${0:A:h}/../.." || exit 2
runtime=()
[[ -n $1 ]] && runtime=(-r $1)
failed=0
compare() { tests/fidelity/compare.sh -d "$device" "${runtime[@]}" "$@" || failed=1; }
typeset -A microphone=(   # the dictation key: SimRun has no dictation
  "iPhone 17 Pro" 345,812,30,42  "iPhone 17e" 333,782,30,42
  "iPhone SE (3rd generation)" 102,626,25,32  "iPad Air 11-inch (M3)" 145,1115,40,45
)
for device in "iPhone 17 Pro" "iPhone 17e" "iPhone SE (3rd generation)" "iPad Air 11-inch (M3)"; do
  for app in SUI Hello PickerTest; do
    compare -k build/apps/$app.app
    compare -k -s orientation=landscape-left build/apps/$app.app
  done
  compare -k -s keyboard=software -i ${microphone[$device]} build/apps/HIDTest.app -focus YES
  compare -k -s appearance=dark -s increase-contrast=on -s bold-text=on build/apps/SUI.app
  compare -s text-size=accessibility3 -s battery-level=42 -s data-network=5g -s cellular-bars=2 build/apps/SUI.app
done
exit $failed
