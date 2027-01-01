#!/bin/zsh -f
# check: macos covers=src/host/closed/,src/host/running/,src/host/skyroomd/server/run.m,src/host/skyroomd/server/system.m,src/host/skyroomd/server/state.m,src/host/skyroomd/apps/appdata.m,tests/apps/mactest/
# SkyRoom leaves alone what a client names in a folder that macOS guards, before the first look at it (docs/macos.md). A folder
# of the data directory stands for one, as macOS asks nobody about it. What isn't there would be "No such file" after a look.
guarded=$SKYROOM_DATA/guarded/$PROFILE failures=0
trap 'rm -rf $guarded' EXIT
fail() { echo "FAIL $1"; cat $TMP/out; (( failures++ )); }
refuses() {   # <arguments of skyroom>
  skyroom "$@" > $TMP/out 2>&1 && fail "skyroom $*"
  grep -q "is in a folder that macOS guards" $TMP/out || fail "what skyroom $* says"
}
mkdir -p $guarded && touch $guarded/there
run=(run --detach --headless --mute -p $PROFILE)
for app in $guarded/None.app $guarded/none; do
  refuses $run $app
  refuses run --headless -p $PROFILE $app
done
refuses capture -o $TMP/captured $guarded/None.app
refuses capture -p $PROFILE -o $TMP/captured $guarded/None.app
refuses profiles $guarded/None.app
refuses profiles delete $guarded/None.app $PROFILE
refuses state save -p $PROFILE $guarded/None.app $PROFILE
refuses state restore -p $PROFILE $guarded/None.app $PROFILE
refuses state list $guarded/None.app
refuses state delete $guarded/None.app $PROFILE
refuses store -p $PROFILE $guarded/None.app
refuses devices --runtime $guarded
refuses $run --runtime $guarded $APPS/SystemTest.app
refuses $run --open-url file://$guarded/none $APPS/SystemTest.app
skyroom $run --open-url file:///%ff $APPS/MacTest.app > $TMP/out 2>&1; grep -q "iOS" $TMP/out || fail "a URL of no file"
refuses icloud -p $PROFILE $guarded/None.app
ln -s $guarded $TMP/link
refuses $run $TMP/link/None.app
for app in $APPS/{SystemTest,MacTest}.app; do refuses $run --insert $guarded/none.dylib $app; refuses $run --pick $guarded/none $app; done
refuses $run --mic $guarded/there $APPS/SystemTest.app
refuses $run --camera $guarded/there $APPS/SystemTest.app
refuses $run --record $guarded/none.har $APPS/SystemTest.app
refuses $run $APPS/SystemTest.app $guarded/there
skyroom list | grep -q $PROFILE && fail "one of them runs"

# an app that was somewhere else when it ran
for app in SystemTest MacTest; do
  mkdir $TMP/$app && cp -Rc $APPS/$app.app $TMP/$app
  skyroom $run $TMP/$app/$app.app > $TMP/out 2>&1 || fail "run $app"
done
for app in SystemTest MacTest; do refuses pick $app -p $PROFILE $guarded/none; done
refuses openurl SystemTest -p $PROFILE file://$guarded/none
refuses addmedia SystemTest -p $PROFILE $guarded/there
refuses store SystemTest -p $PROFILE use $guarded/there
refuses eval SystemTest -p $PROFILE "await app.screenshot({ path: '$guarded/none.png' })"
refuses eval SystemTest -p $PROFILE --video $guarded/none.mov 1
refuses eval MacTest -p $PROFILE "await app.screenshot({ path: '$guarded/none.png' })"
for app in SystemTest MacTest; do
  mv $TMP/$app $TMP/$app-before && ln -s $guarded $TMP/$app
  refuses relaunch $app -p $PROFILE
  skyroom list | grep $PROFILE | grep -q $app || fail "$app was quit for a relaunch that can't be"
  skyroom quit $app -p $PROFILE > $TMP/out 2>&1 || fail "quit $app"
done
[[ $(print $guarded/*) == $guarded/there ]] || fail "files written there"

# what SkyRoom looks up by itself: the name of an app that ran, and the StoreKit file of the scheme that built one
moved=$TMP/moved/Moved.app id=com.example.skyroom.$PROFILE
mkdir ${moved:h} && cp -Rc $APPS/SystemTest.app $moved
plutil -replace CFBundleIdentifier -string $id $moved/Info.plist
plutil -replace CFBundleDisplayName -string $PROFILE-name $moved/Info.plist
codesign -f -s - $moved 2> /dev/null
skyroom run --detach --headless --mute $moved > $TMP/out 2>&1 || fail "run an app with an ID of its own"
skyroom quit $id > $TMP/out 2>&1 || fail "quit the app with an ID of its own"
skyroom state save $PROFILE-name before > $TMP/out 2>&1 || fail "save the data of an app that is elsewhere"
mv $moved $guarded && ln -s $guarded/Moved.app $moved
plutil -replace CFBundleDisplayName -string $PROFILE-new $guarded/Moved.app/Info.plist
skyroom profiles $PROFILE-new > $TMP/out 2>&1 && fail "the name of an app that is there now"
skyroom profiles Moved > $TMP/out 2>&1 || fail "the file name of an app that is there now"
refuses state save $id after        # its extensions, whose data the state would lack, are there
refuses state restore $id before
refuses store $id
skyroom profiles delete $id default > $TMP/out 2>&1 && skyroom state delete $id before > $TMP/out 2>&1 || fail "delete its data"

# sells <what> <yes | no> <project> <StoreKit file, from project.xcworkspace>
sells() {
  local built=$TMP/built-${1// /-} container
  mkdir -p $built $3/xcshareddata/xcschemes && cp -Rc $APPS/SystemTest.app $built
  plutil -create xml1 $built/info.plist
  plutil -insert WorkspacePath -string $3 $built/info.plist
  print "<Scheme><LaunchAction><BuildableProductRunnable><BuildableReference BuildableName=\"SystemTest.app\"/></BuildableProductRunnable>
    <StoreKitConfigurationFileReference identifier=\"$4\"/></LaunchAction></Scheme>" > $3/xcshareddata/xcschemes/SystemTest.xcscheme
  skyroom $run $built/SystemTest.app > $TMP/out 2>&1 || fail "run with $1"
  container=($SKYROOM_DATA/Containers/Data/Profiles/*/$PROFILE/Library/SkyRoom/StoreKit/scheme.storekit(N))
  [[ $2 == ${${container:+yes}:-no} ]] || fail "$1: the scheme's StoreKit file is $container"
  skyroom quit SystemTest -p $PROFILE > $TMP/out 2>&1 || fail "quit with $1"
}
store=$ROOT/tests/system/Products.storekit
ln -s $guarded/Shop $TMP/closed
mkdir $TMP/Shop $guarded/Shop && cp $store $TMP/Shop && cp $store $guarded/Shop
sells "an open project" yes $TMP/Open.xcodeproj ../../Shop/Products.storekit
sells "a guarded project" no $guarded/Closed.xcodeproj ../../Shop/Products.storekit
sells "a guarded file" no $TMP/Linked.xcodeproj ../../closed/Products.storekit
(( ! failures )) && echo ok
exit $(( failures > 0 ))
