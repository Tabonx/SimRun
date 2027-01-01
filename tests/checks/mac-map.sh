#!/bin/zsh -f
# check: needs=network any-runtime macos
# check: covers=src/host/skyroomd/isolation/,src/mac/hide.m,src/mac/ticks.m
# A map in a macOS app shows a city from close up, for which geod gives the app files of its own, and not only its grid.
fail() { echo "FAIL $1"; cat $TMP/out; exit 1; }
trap 'skyroom quit MacTest -p $PROFILE > /dev/null 2>&1' EXIT
skyroom run --detach --headless --mute -p $PROFILE $APPS/MacTest.app > $TMP/out 2>&1 || fail "launch"
skyroom eval MacTest -p $PROFILE -f - > $TMP/out 2>&1 <<'JS' || fail "open a map"
objc.send(objc.send('NSBundle', 'bundleWithPath:', '/System/Library/Frameworks/MapKit.framework'), 'load');
const frame = { x: 0, y: 0, width: 400, height: 300 }, make = (name, ...init) => objc.send(objc.send(name, 'alloc'), ...init);
const window = make('NSWindow', 'initWithContentRect:styleMask:backing:defer:', { ...frame, x: 100, y: 100 }, 1, 2, false), map = make('MKMapView', 'initWithFrame:', frame);
objc.send('Probe', 'putAway::', 'MacTest', 'close');
objc.send(window, 'setContentView:', map);
objc.send(window, 'makeKeyAndOrderFront:', null);
objc.send(map, 'setRegion:', [[37.3349, -122.009], [0.01, 0.01]]);
JS
for i in {1..60}; do
  skyroom screenshot MacTest -p $PROFILE $TMP/map.png --scale 1 --now > $TMP/out 2>&1 || fail "picture"
  size=$(stat -f %z $TMP/map.png)
  (( size > 40000 )) && { echo "$size bytes"; exit 0; }   # the grid alone: about 8000
  sleep 0.5
done
fail "the map stays empty, its picture has $size bytes"
