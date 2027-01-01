#!/bin/zsh -f
# check: parts=ios,mac any-runtime=mac macos=mac
# check: covers=src/script/objcbridge.m
# objc.send takes and returns structs of doubles, in registers and by reference, and refuses any other.
app=Hello
[[ $PART == mac ]] && app=MacTest
trap 'skyroom quit $app -p $PROFILE > /dev/null 2>&1' EXIT
skyroom run --detach --headless --mute -p $PROFILE $APPS/$app.app > /dev/null || exit 1
skyroom eval $app -p $PROFILE -f - <<'JS'
const load = name => objc.send(objc.send('NSBundle', 'bundleWithPath:', `/System/Library/Frameworks/${name}.framework`), 'load');
load('MapKit');
const Value = 'NSValue', layer = objc.send('CALayer', 'layer'), request = objc.send(objc.send('MKLocalSearchRequest', 'alloc'), 'init');
const turned = [0, 1, -1, 0, 10, 20], region = [[50.5, 14.25], [0.5, 0.25]], matrix = [...Array(16).keys()].map(i => i + 0.5);

expect(objc.send(objc.send(objc.send('CLLocation', 'alloc'), 'initWithLatitude:longitude:', 50.5, 14.25), 'coordinate')).toEqual([50.5, 14.25]);
expect(objc.send(objc.send(Value, 'valueWithMKCoordinate:', [50.5, 14.25]), 'MKCoordinateValue')).toEqual([50.5, 14.25]);
objc.send(request, 'setRegion:', region);
expect(objc.send(request, 'region')).toEqual(region);
const edges = objc.class('UIView') ? ['valueWithUIEdgeInsets:', 'UIEdgeInsetsValue'] : ['valueWithEdgeInsets:', 'edgeInsetsValue'];
expect(objc.send(objc.send(Value, edges[0], [1, 2, 3, 4]), edges[1])).toEqual([1, 2, 3, 4]);
objc.send(layer, 'setAffineTransform:', turned);
expect(objc.send(layer, 'affineTransform')).toEqual(turned);
expect(objc.send(objc.send(Value, 'valueWithCATransform3D:', matrix), 'CATransform3DValue')).toEqual(matrix);
objc.send(layer, 'setBounds:', { x: 1, y: 2, width: 3, height: 4 });
expect(objc.send(layer, 'bounds')).toEqual({ x: 1, y: 2, width: 3, height: 4 });

const fails = (re, ...call) => {
  let said = 'nothing';
  try {
    objc.send(...call);
  } catch (e) {
    said = e.message;
  }
  expect(said).toMatch(re);
};
fails(/^objc.send: {CLLocationCoordinate2D=dd} is an array of its 2 fields/, Value, 'valueWithMKCoordinate:', { latitude: 50.5, longitude: 14.25 });
fails(/^objc.send: {CLLocationCoordinate2D=dd} is an array of its 2 fields/, Value, 'valueWithMKCoordinate:', [50.5]);
fails(/^objc.send: {[^=]*=dd} is an array of its 2 fields/, request, 'setRegion:', [[50.5, 14.25], 1]);
fails(/north isn't a number/, Value, 'valueWithMKCoordinate:', ['north', 14.25]);
expect(objc.send(request, 'region')).toEqual(region);
for (const wrong of [[1, 2, 3, 4], { x: 1, y: 2, width: 3 }, { x: 1, y: 2, width: 3, height: '4' }, 4, null, undefined]) {
  fails(/^objc.send: CGRect is { x, y, width, height }, all of them numbers/, layer, 'setBounds:', wrong);
}
fails(/^objc.send: CGPoint is { x, y }, all of them numbers/, layer, 'setPosition:', [1, 2]);
fails(/^objc.send: CGSize is { width, height }, all of them numbers/, layer, 'setShadowOffset:', { x: 1, y: 2 });
expect(objc.send(layer, 'bounds')).toEqual({ x: 1, y: 2, width: 3, height: 4 });
fails(/unsupported argument type {_NSRange=QQ}/, Value, 'valueWithRange:', [0, 1]);
fails(/unsupported return type {_NSRange=QQ}/, objc.send(objc.send('NSTextStorage', 'alloc'), 'init'), 'editedRange');
JS
