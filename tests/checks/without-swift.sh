#!/bin/zsh -f
# check: covers=src/host/skyroom/reload/,src/host/skyroom/build/,src/host/skyroom/test/testtarget
# What `reload`, `build` and `test` say for an app that isn't built from Swift or by Xcode.
fail() { echo "FAIL $1"; cat $TMP/out; exit 1; }
refused() {   # <exit status> <text> <arguments of skyroom>
  skyroom ${@:3} > $TMP/out 2>&1
  (( $? == $1 )) || fail "exit status of skyroom ${@:3}"
  grep -qF -- "$2" $TMP/out || fail "skyroom ${@:3} doesn't say \"$2\""
}
app=$TMP/NoSwift.app
mkdir $app
sed 's/WebTest/NoSwift/; s/webtest/noswift/' $ROOT/tests/apps/webtest/Info.plist > $app/Info.plist
xcrun -sdk iphonesimulator clang -target arm64-apple-ios17.0-simulator -g -fobjc-arc -framework UIKit -framework WebKit -framework QuartzCore \
  $ROOT/tests/apps/webtest/main.m -o $app/NoSwift || exit 1
skyroom run --detach --headless --mute -p $PROFILE $app > $TMP/out 2>&1 || fail "run"
pid=$(sed -n 's/.*: pid \([0-9]*\),.*/\1/p' $TMP/out)
refused 8 "skyroom relaunch $pid" reload NoSwift -p $PROFILE
refused 8 "skyroom relaunch $pid" reload NoSwift -p $PROFILE $ROOT/tests/apps/webtest/main.m
refused 8 "skyroom relaunch $pid" reload NoSwift -p $PROFILE --watch
skyroom quit NoSwift -p $PROFILE

touch $TMP/App.csproj
refused 2 "not App.csproj" build $TMP/App.csproj
refused 1 "dotnet test" test $TMP/App.csproj
echo ok
