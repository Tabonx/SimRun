#!/bin/zsh
# axref.sh <simulator udid> <App.app> <steps file> [launch arguments]: the app in the real Simulator, driven through
# XCUITest by the steps (Reference.swift), printing the accessibility trees it sees.
set -e
udid=$1 app=${2:A} steps=$3
shift 3
here=${0:A:h} out=${0:A:h:h:h}/build/reference
platform=$(xcrun --sdk iphonesimulator --show-sdk-platform-path)
fw=$platform/Developer/Library/Frameworks
runner=$out/Reference-Runner.app
if [[ ! -d $runner || $here/Reference.swift -nt $runner ]]; then
  rm -rf $out
  mkdir -p $out
  cp -R $platform/Developer/Library/Xcode/Agents/XCTRunner.app $runner
  mv $runner/XCTRunner $runner/Reference-Runner
  plutil -replace CFBundleExecutable -string Reference-Runner $runner/Info.plist
  plutil -replace CFBundleName -string Reference-Runner $runner/Info.plist
  plutil -replace CFBundleIdentifier -string com.tabonx.skyroom.reference.xctrunner $runner/Info.plist
  bundle=$runner/PlugIns/Reference.xctest
  mkdir -p $bundle
  xcrun -sdk iphonesimulator swiftc -target arm64-apple-ios17.0-simulator -module-name Reference -emit-library -Xlinker -bundle \
    -F $fw -I $platform/Developer/usr/lib -L $platform/Developer/usr/lib -framework XCTest -framework XCUIAutomation \
    $here/Reference.swift -o $bundle/Reference
  plutil -create xml1 $bundle/Info.plist
  plutil -insert CFBundleExecutable -string Reference $bundle/Info.plist
  plutil -insert CFBundleIdentifier -string com.tabonx.skyroom.reference $bundle/Info.plist
  plutil -insert CFBundlePackageType -string BNDL $bundle/Info.plist
  plutil -insert CFBundleName -string Reference $bundle/Info.plist
  codesign -s - -f --deep $bundle $runner 2>/dev/null
fi
run=$out/run.xctestrun
python3 -I - $run $runner $app $steps "$*" <<'PY'
import plistlib, sys
run, runner, app, steps, args = sys.argv[1:]
developer = '__PLATFORMS__/iPhoneSimulator.platform/Developer'
identifier = plistlib.load(open(app + '/Info.plist', 'rb'))['CFBundleIdentifier']
env = {'AXREF_APP': identifier, 'AXREF_ARGS': args, 'AXREF_STEPS': open(steps).read()}
plistlib.dump({'__xctestrun_metadata__': {'FormatVersion': 1}, 'Reference': {
  'TestBundlePath': '__TESTHOST__/PlugIns/Reference.xctest', 'TestHostPath': runner, 'UITargetAppPath': app,
  'TestHostBundleIdentifier': 'com.tabonx.skyroom.reference.xctrunner', 'IsUITestBundle': True, 'IsXCTRunnerHostedTestBundle': True,
  'ProductModuleName': 'Reference', 'EnvironmentVariables': env, 'TestingEnvironmentVariables': {
    'DYLD_FRAMEWORK_PATH': developer + '/Library/Frameworks:' + developer + '/Library/PrivateFrameworks',
    'DYLD_LIBRARY_PATH': developer + '/usr/lib'},
  'DependentProductPaths': [runner, app]}}, open(run, 'wb'))
PY
xcrun simctl bootstatus $udid -b >/dev/null
xcodebuild test-without-building -xctestrun $run -destination id=$udid 2>&1
