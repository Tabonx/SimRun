#!/bin/zsh
# `skyroom test` (docs/xctest.md) on the bundles in build/xctest: each test must end as it is meant to.
# check: own-server=ui-apps,ui-alerts,ui-around,ui-location,ui-keyboard,jump-around timeout=600 parts=bundle,cases,crashes,mac,mac-ui,ui-taps,ui-apps,ui-screen,ui-alerts,ui-around,ui-location,ui-keyboard,ui-other,jump,jump-around slow=ui-alerts,ui-around,jump-around any-runtime=mac,mac-ui macos=mac,mac-ui
# check: covers=src/host/skyroom/test/,src/sim/shims/xctest/ covers=crashes:src/host/skyroomd/crash/
# check: covers=ui-keyboard:src/sim/shims/app/keyboard/,src/sim/shims/app/textinput/,tests/apps/keyboardtest/ covers=ui-apps:src/sim/shims/app/springboard/
# check: covers=ui-around:src/sim/shims/app/springboard/banners.m covers=jump:src/sim/shims/determinism/jump.m,src/sim/shims/app/webkit/webkit.m
# check: covers=jump-around:src/sim/shims/determinism/jump.m
# check: covers=mac:src/mac/xctest/,src/mac/mac,src/mac/hide.m,src/mac/entitlements.m,src/host/closed/,src/host/skyroomd/server/mac.m,src/host/skyroomd/apps/maccopy,src/host/skyroomd/isolation/,tests/mac/,tests/apps/mactest/
# check: covers=mac-ui:src/mac/,src/host/skyroomd/server/mac.m,tests/mac/,tests/apps/mactest/
# check: covers=ui-alerts:src/sim/shims/app/springboard/content.m
cd $ROOT
work=$TMP
failures=0
part() { [[ ${PART:-$1} == $1 ]]; }
fail() { print "FAIL $*"; (( failures++ )); }

# check <what> <exit status> <expected "status test" lines> <arguments>
check() {
  local what=$1 want=$2 expected=$3 got exit
  shift 3
  skyroom test -p $PROFILE --json "$@" > $work/out
  exit=$?
  got=$(python3 -c '
import json, sys
last = {}
for line in open(sys.argv[1]):
    r = json.loads(line)
    if "test" in r and last.get(r["test"]) not in ("failed", "crashed"):
        last[r["test"]] = r.get("status", "listed")
print("\n".join(sorted(f"{s} {t}" for t, s in last.items())))' $work/out)
  if [[ $exit == $want && $got == "$(print -r -- $expected | sort)" ]]; then
    print "ok   $what"
  else
    fail "$what: exit status $exit, expected $want"
    diff <(print -r -- $expected | sort) <(print -r -- $got)
    grep '"issues":\[[^]]' $work/out | grep -v '"message":"[^"]*on purpose'
  fi
}

own='crashed DeadlyTests/test1Crashes()
passed DeadlyTests/test3RunsAfterACrash()
passed LegacyTests/testPasses()
failed LegacyTests/testFails()
failed LegacyTests/testThrows()
skipped LegacyTests/testSkips()
expected failure LegacyTests/testExpectedFailure()
passed LegacyTests/testAwaits()
skipped LegacyTests/testTextThatAPageAddsLater()
passed LegacyTests/testOfALinkedModule()
failed LinkedTests/fails()
passed LinkedTests/takes(number:)
skipped LinkedTests/takesNothing(number:)
skipped DisabledTests/isOff()
failed StoppedTests/test1StopsAtItsFirstFailure()
passed StoppedTests/test2RunsAfterwards()
passed ModernTests/passes()
failed ModernTests/fails()
skipped ModernTests/skips()
skipped ConfinedTests/testCannotReadTheMac()
failed ModernTests/takes(number:)
failed ModernTests/takesInOrder(number:)
expected failure ModernTests/knownIssue()
skipped TogetherTests/runsMeanwhile()
skipped TogetherTests/crashes()
skipped TogetherTests/crashesElsewhere()
skipped TogetherTests/crashesOnce()
skipped AllCrashTests/a()
skipped AllCrashTests/b()
skipped AllCrashTests/c()
skipped AllCrashTests/d()
skipped AllCrashTests/e()
skipped AllCrashTests/f()
skipped CutTests/cases(n:)
skipped CutTests/crashesFirst()
skipped CutTests/crashesLater(n:)
skipped RunLoopTests/startsATimerThatCrashes()
skipped RunLoopTests/runsTheRunLoop()
passed NamesakeTests/testRunsOnce()
passed RenamedTests/testOfALinkedModule()
passed RenamedTests/testPasses()
skipped RenamedTests/testCrashes()
passed NamedTests/Nested/takes(number:)
passed Příběhy/čte()
passed outsideOfASuite()'
bundle=build/xctest/UnitTests.xctest

# library <platform> <folder>: a library with tests, in the process of a bundle
library() {
  python3 -c '
import plistlib, sys
agent = f"__PLATFORMS__/{sys.argv[1]}.platform/Developer/Library/Xcode/Agents/xctest"
plistlib.dump({"UnitTests": {"BlueprintName": "UnitTests", "TestHostPath": agent, "TestBundlePath": sys.argv[2] + "/UnitTests.xctest",
                             "EnvironmentVariables": {"DYLD_INSERT_LIBRARIES": sys.argv[2] + "/libLoaded.dylib"}}}, open(sys.argv[3], "wb"))' $1 $ROOT/$2 $work/library.xctestrun
  check "tests in a library" 1 "$3
passed LoadedTests/passes()
passed String/inASuiteOfTheSystem()
passed outsideOfASuiteInALibrary()" $work/library.xctestrun
  check "tests in a library by name, one of them not to be found by it" 1 "passed LoadedTests/passes()
passed outsideOfASuiteInALibrary()
failed String/inASuiteOfTheSystem()" --only LoadedTests --only outsideOfASuiteInALibrary --only String $work/library.xctestrun
}

if part bundle; then
check "an app's tests" 1 "$own
skipped DeadlyTests/test2Hangs()
passed LegacyTests/testWindowOfTheHost()
failed XCTestRunTests/testTakesItsArgumentsAndEnvironment()" build/xctest/SUI.app
check "an .xctestrun file: its arguments, environment and skipped tests" 1 "$(print -r -- "$own" | grep -v 'ModernTests/skips')
passed LegacyTests/testWindowOfTheHost()
passed XCTestRunTests/testTakesItsArgumentsAndEnvironment()" --only UnitTests build/xctest/SUI.xctestrun
check "a test bundle on its own, in two processes" 1 "$own
skipped DeadlyTests/test2Hangs()
skipped LegacyTests/testWindowOfTheHost()
failed XCTestRunTests/testTakesItsArgumentsAndEnvironment()" --jobs 2 --junit $work/junit.xml $bundle
library iPhoneSimulator build/xctest "$own
skipped DeadlyTests/test2Hangs()
skipped LegacyTests/testWindowOfTheHost()
failed XCTestRunTests/testTakesItsArgumentsAndEnvironment()"
guarded=$SKYROOM_DATA/guarded/$PROFILE
trap 'rm -rf $guarded' EXIT
mkdir -p $guarded && cp -Rc $bundle $guarded
skyroom test -p $PROFILE $guarded/UnitTests.xctest > $work/refused 2>&1 && fail "a test bundle ran in a guarded folder"
grep -q "UnitTests.xctest is in a folder that macOS guards" $work/refused || fail "why a test bundle doesn't run in a guarded folder: $(<$work/refused)"
python3 -c '
import sys, xml.etree.ElementTree as x
s = x.parse(sys.argv[1]).getroot()[0]
sys.exit((s.get("tests"), s.get("failures"), s.get("skipped"), len(s)) != ("48", "9", "24", 48))' $work/junit.xml || fail "the JUnit report"
fi

if part cases; then
passing=(--only LegacyTests/testPasses --only ModernTests/passes)
skyroom test -p $PROFILE $passing $bundle | grep -q "printed by" && fail "what a passed test printed, unasked"
skyroom test -p $PROFILE -v $passing $bundle > $work/verbose
[[ $(grep -c "^printed by " $work/verbose) == 2 ]] || fail "what passed tests printed"
[[ $(< $work/verbose) == *"testPasses]' started."$'\n'"printed by a test that passes"$'\n'"Test Case "* ]] || fail "between which lines it is"
NAP=3 STDERR_ELSEWHERE=1 skyroom test -p $PROFILE -v --only LegacyTests/testAwaits $passing $bundle > $work/verbose & late=$!
until skyroom list | grep -q $PROFILE; do sleep 0.05; done
kill -STOP $late
while skyroom list | grep -q $PROFILE; do sleep 0.2; done
kill -CONT $late
wait $late
got=$(grep -oE "^printed by .*|^✓ [^ ]*" $work/verbose)
[[ $got == "✓ LegacyTests/testAwaits()
printed by a test that passes
✓ LegacyTests/testPasses()
printed by one of Swift Testing
✓ ModernTests/passes()" ]] || fail "results among what tests printed, read late: $got"
skyroom test -p $PROFILE -v --json $passing $bundle 2> $work/verbose | python3 -c 'import json, sys; [json.loads(l) for l in sys.stdin]' \
  && [[ $(grep -c "^printed by " $work/verbose) == 2 ]] || fail "what passed tests printed, with --json"
skyroom test -p $PROFILE -v $passing build/xctest/SUI.xctestrun > $work/verbose
(( $(grep -c . $work/verbose) < 30 )) || fail "what iOS's libraries log is printed"
[[ $(grep -c "\[com.example.tests:words\] logged by one of Swift Testing$" $work/verbose) == 1 ]] || fail "what a test logged"
OS_ACTIVITY_DT_MODE=1 skyroom test -p $PROFILE -v $passing build/xctest/SUI.xctestrun > $work/verbose
(( $(grep -c . $work/verbose) > 30 )) || fail "what iOS's libraries log, asked for"
print secret > $work/secret
SECRET=$work/secret check "confined tests" 0 "passed ConfinedTests/testCannotReadTheMac()
passed LegacyTests/testPasses()" --sandbox --only ConfinedTests --only LegacyTests/testPasses $bundle
NAP=60 check "a minute that only passes, skipped" 0 "passed LegacyTests/testAwaits()" --timeout 30 --clock jump --only LegacyTests/testAwaits $bundle
check "tests by name" 0 "passed LegacyTests/testPasses()
passed ModernTests/passes()
passed RenamedTests/testPasses()
passed outsideOfASuite()" -o LegacyTests/testPasses -o "UnitTests/ModernTests/passes()" -o "RenamedTests/testPasses()" -o outsideOfASuite $bundle
check "no test by that name" 1 "" --only Nothing $bundle
check "no test by one of the names" 1 "passed LegacyTests/testPasses()" --only LegacyTests/testPasses --only LegacyTests/testPass $bundle
grep -q "no test ran for --only LegacyTests/testPass\"" $work/out || fail "which name has no test"
check "--list" 0 "listed DeadlyTests/test1Crashes()
listed DeadlyTests/test3RunsAfterACrash()" --list --only DeadlyTests --skip DeadlyTests/test2Hangs $bundle
skyroom test -p $PROFILE --only LegacyTests/testFails $bundle | grep -q 'tests/xctest/UnitTests.swift:[0-9]*: XCTAssertEqual failed: ("2") is not equal to ("3") - sum' || fail "a failure's place"
skyroom test -p $PROFILE --json --only LegacyTests/testFails $bundle | grep -q '"symbol":"LegacyTests.testFails()"' || fail "the callers of a failure"
fi

if part crashes; then
HANG=1 check "a test that hangs" 1 "timed out DeadlyTests/test2Hangs()
passed DeadlyTests/test3RunsAfterACrash()" --timeout 5 --only DeadlyTests --skip DeadlyTests/test1Crashes $bundle
# TogetherTests are the share of the last process
CRASH_TOGETHER=elsewhere check "which of the tests that ran at once crashed" 1 "passed LegacyTests/testPasses()
skipped LegacyTests/testSkips()
passed ModernTests/passes()
skipped ModernTests/skips()
passed TogetherTests/runsMeanwhile()
skipped TogetherTests/crashes()
crashed TogetherTests/crashesElsewhere()
skipped TogetherTests/crashesOnce()" --jobs 3 -o LegacyTests/testPasses -o LegacyTests/testSkips -o ModernTests/passes -o ModernTests/skips -o TogetherTests $bundle
together=(-v --only TogetherTests/runsMeanwhile)
# macOS keeps the reports of 25 crashes for one name
host=$work/Host$$.app
ditto build/xctest/SUI.app $host && mv $host/SUI $host/Host$$ && plutil -replace CFBundleExecutable -string Host$$ $host/Info.plist && codesign -s - -f $host 2> /dev/null
CRASH_TOGETHER=once skyroom test -p $PROFILE $together --only TogetherTests/crashesOnce $host > $work/once 2> $work/told
[[ $(grep -c "Test run started" $work/once) == 3 ]] || fail "how often tests run again that don't crash again"
grep -q "✗ UnitTests failed" $work/once && grep -q "while these ran at once, but not when they ran again: .*crashesOnce()" $work/once || fail "a crash that doesn't come again"
for shown in "while 2 tests ran at once" "^  TogetherTests/crashesOnce()" " in crashOnAnotherThread() "; do
  grep -q -- "$shown" $work/told || fail "before they run again: $shown"
done
CRASH_TOGETHER=here skyroom test -p $PROFILE $together --only TogetherTests/crashes $host > $work/named 2> $work/told
[[ $(grep -c "Test run started" $work/named) == 2 ]] && grep -q "✗ TogetherTests/crashes() crashed" $work/named && ! grep -q "ran at once" $work/told \
  || fail "a crash whose backtrace names the test"
grep -q "^ .* TogetherTests.crashes() " $work/named || fail "where a test crashed"
CRASH_TOGETHER=all skyroom test -p $PROFILE -v --only AllCrashTests $host > $work/all 2> $work/told
[[ $(grep -c "✗ AllCrashTests/.() crashed" $work/all) == 6 && $(grep -c "ran at once" $work/told) == 1 ]] || fail "tests that all crash"
(( $(grep -c "Test run started" $work/all) <= 11 )) || fail "how many processes it takes to find 6 tests that crash"
CRASH_TOGETHER=cut skyroom test -p $PROFILE --only CutTests $host > $work/cut 2> /dev/null
grep -q "✗ CutTests/cases(n:) failed" $work/cut && grep -q "^3 tests: 0 passed, 3 failed" $work/cut || fail "a test that others' crashes stopped between its cases"
CRASH_TOGETHER=timer check "a crash in what another test's run loop called" 1 "crashed RunLoopTests/startsATimerThatCrashes()
passed RunLoopTests/runsTheRunLoop()" --only RunLoopTests $host
CRASH_TOGETHER=renamed check "a crash in a class with another name in Objective-C" 1 "crashed RenamedTests/testCrashes()
passed RenamedTests/testOfALinkedModule()
passed RenamedTests/testPasses()" --only RenamedTests $host
cp $TESTS/crashtest $work/Host$$
for (( try = 1; try <= 40; try++ )); do skyroom run $work/Host$$ segv 2>&1 | grep -q "macOS wrote no report of this crash" && break; done
for (( try = 1; try <= 5; try++ )); do   # now and then macOS takes an equal crash for a new one and does save it
  CRASH_TOGETHER=here skyroom test -p $PROFILE $together --only TogetherTests/crashes $host > $work/beyond 2> $work/told
  grep -q "macOS wrote no report of this crash, as it has 25" $work/beyond && break
done
(( try <= 5 )) && grep -q "✗ TogetherTests/crashes() crashed" $work/beyond || fail "why a crash has no report"
[[ $(grep -c "Test run started" $work/beyond) == 3 ]] || fail "a test named by the report of an earlier crash"
skyroom test -p $PROFILE --only DeadlyTests/test1Crashes $bundle | grep -q "UnitTests.swift:[0-9]*: Fatal error: crash on purpose" || fail "what a crashed test printed"
CRASH_LATE=1 skyroom test -p $PROFILE --only DeadlyTests/test1Crashes $bundle > $work/late & late=$!
until skyroom list | grep -q $PROFILE; do sleep 0.05; done
kill -STOP $late
while skyroom list | grep -q $PROFILE; do sleep 0.2; done
kill -CONT $late
wait $late
grep -q "Fatal error: crash on purpose" $work/late || fail "what a crashed test printed, read late"
fi

# watch <app>...: what a user could notice of each goes to $work/<app>, which is also the name of the folder with its profiles
profiles=$SKYROOM_DATA/Containers/Data/Mac/Profiles
watch() {
  watchers=()
  for app in $@; do
    build/tests/macwatch $profiles/$app/$PROFILE $work/$app & watchers+=($!)
    until grep -q watching $work/$app 2> /dev/null; do kill -0 $! || { fail macwatch; exit 1; }; sleep 0.1; done
  done
}

# macOS apps: hidden, and in a folder that macOS guards from a copy. A folder of the data directory stands for one, as nobody is asked about it
if part mac; then
mac=build/xctest/mac
trap 'kill $watchers 2> /dev/null; rm -rf $SKYROOM_DATA/guarded/$PROFILE' EXIT
watch com.example.skyroom.mactest xctest
mac_own="$own
skipped DeadlyTests/test2Hangs()
passed MacTests/testShowsAWindow()
passed MacTests/testHasItsOwnData()
passed MacTests/testAttaches()
passed ExitTests/exits()
passed ExitTests/crashes()
failed ExitTests/exitsOtherwise()
skipped ExitTests/hangs()
passed ExitTests/hasTheEntitlementsAndTheKeychain()
passed ExitTests/staysHiddenWithTheDataOfItsProfile()"
check "a macOS app's tests" 1 "$mac_own
passed LegacyTests/testWindowOfTheHost()
failed XCTestRunTests/testTakesItsArgumentsAndEnvironment()" $mac/MacTest.app
check "a macOS test bundle on its own, in two processes" 1 "$mac_own
skipped LegacyTests/testWindowOfTheHost()
failed XCTestRunTests/testTakesItsArgumentsAndEnvironment()" --jobs 2 $mac/UnitTests.xctest
library MacOSX $mac "$mac_own
skipped LegacyTests/testWindowOfTheHost()
failed XCTestRunTests/testTakesItsArgumentsAndEnvironment()"
# The other bundle can't be loaded, so a run that starts it fails. It is left out only when its binary shows that the suite isn't there
mkdir $work/two && ditto $mac/UnitTests.xctest $work/two/UnitTests.xctest && ditto $mac/UnitTests.xctest $work/two/Other.xctest
cp build/bin/skyroom $work/two/Other.xctest/Contents/MacOS/UnitTests
python3 -c '
import plistlib, sys
agent = "__PLATFORMS__/MacOSX.platform/Developer/Library/Xcode/Agents/xctest"
plistlib.dump({n: {"BlueprintName": n, "TestHostPath": agent, "TestBundlePath": f"__TESTROOT__/{n}.xctest"} for n in ("Other", "UnitTests")}, open(sys.argv[1], "wb"))' $work/two/two.xctestrun
check "a suite of one bundle of two" 0 "passed NamedTests/Nested/takes(number:)
passed LinkedTests/takes(number:)
passed LegacyTests/testPasses()" --only NamedTests --only "LinkedTests/takes(number:)" --only LegacyTests/testPasses $work/two/two.xctestrun
for name test in Příběhy "Příběhy/čte()" outsideOfASuite "outsideOfASuite()"; do
  check "every bundle for $name" 1 "failed Other
passed $test" --only $name $work/two/two.xctestrun
done
install_name_tool -change /usr/lib/libobjc.A.dylib @rpath/TestingMore.framework/TestingMore $work/two/Other.xctest/Contents/MacOS/UnitTests 2> /dev/null
check "a bundle whose library may have the suite" 1 "failed Other
passed LegacyTests/testPasses()" --only LegacyTests/testPasses $work/two/two.xctestrun
HANG=1 check "an exit test that hangs" 1 "timed out ExitTests/hangs()" --timeout 5 --only ExitTests/hangs $mac/MacTest.app
ps -axEwwo command | grep -q "[H]OME=$profiles/com.example.skyroom.mactest/$PROFILE " && fail "the process of an exit test that hangs goes on"
kill $watchers; wait $watchers
for app in com.example.skyroom.mactest xctest; do
  [[ $(grep -c . $work/$app) == 2 && $(tail -1 $work/$app) == samples=*windows=<1-> ]] || fail "a user would have noticed $app, or the watcher nothing: $(<$work/$app)"
done
watchers=()

guarded=$SKYROOM_DATA/guarded/$PROFILE some=(--only LegacyTests/testPasses --only XCTestRunTests --only MacTests)
ditto $mac $guarded/Products
passed='passed LegacyTests/testPasses()
passed MacTests/testShowsAWindow()
passed MacTests/testHasItsOwnData()
passed MacTests/testAttaches()'
check "an .xctestrun file in a guarded folder" 0 "$passed
passed XCTestRunTests/testTakesItsArgumentsAndEnvironment()" $some --skip UITests --attachments $guarded/kept $guarded/Products/MacTest.xctestrun
[[ $(cat $guarded/kept/*(N)) == attached ]] || fail "what a test attached"
for tests in $guarded/Products/{UnitTests.xctest,MacTest.app,MacTest.app/Contents/PlugIns/UnitTests.xctest}; do
  skyroom test -p $PROFILE $tests > $work/refused 2>&1 && fail "${tests#$guarded/} ran in a guarded folder"
  grep -q "is in a folder that macOS guards" $work/refused || fail "why ${tests#$guarded/} doesn't run in a guarded folder: $(<$work/refused)"
done

# The server notes the branch that a run is from, but not from a folder it would have to ask for
project=$guarded/project
mkdir -p $project/.git/worktrees/linked $work/{open/.git,linked,derived}
print "ref: refs/heads/seen-open" > $work/open/.git/HEAD
print "ref: refs/heads/seen-closed" | tee $project/.git/HEAD > $project/.git/worktrees/linked/HEAD
print "gitdir: $project/.git/worktrees/linked" > $work/linked/.git
plutil -create xml1 $work/derived/info.plist
plutil -insert WorkspacePath -string $project/App.xcodeproj $work/derived/info.plist
# noted <folder>: the branch in the record of the run from there, or "none"
noted() {
  local record run
  for record in ${SKYROOMD_LOG:h}/runs/*.plist; do
    run=$(plutil -p $record 2> /dev/null)
    [[ $run == *"\"cwd\" => \"${1:A}\""* ]] || continue
    [[ $run =~ 'seen-[a-z]+' ]] && print $MATCH || print none
  done
}
for folder want in $work/open seen-open $work/linked none $work/derived none $project none; do
  (cd $folder && skyroom test -p $PROFILE --only LegacyTests/testPasses $ROOT/$mac/UnitTests.xctest) > $work/from || fail "tests run from $folder: $(<$work/from)"
  for (( i = 0; i < 50; i++ )); do
    branch=$(noted $folder)
    [[ -n $branch ]] && break
    sleep 0.1
  done
  [[ $branch == $want ]] || fail "the branch noted of a run from $folder: ${branch:-no record}, expected $want"
done
SECRET=$guarded/Products/MacTest.xctestrun check "what lies there, for the tests" 0 "passed ConfinedTests/testCannotReadTheMac()" --only ConfinedTests $mac/UnitTests.xctest
skyroom test -p $PROFILE -v --only MacTests/testHasItsOwnData $mac/MacTest.xctestrun > $work/verbose
grep -q "^home: .*/Containers/Data/Mac/Profiles/com.example.skyroom.mactest/$PROFILE, bundle: .*\.mac/.*/MacTest.app/Contents/PlugIns/UnitTests.xctest$" $work/verbose || fail "whose data a test has"
(( $(grep -c . $work/verbose) < 30 )) || fail "what macOS's libraries log is printed"
check "a window for the tests of a macOS app" 1 "failed UnitTests" --window --only UnitTests $mac/UnitTests.xctest
fi

if part mac-ui; then
mac=build/xctest/mac/MacTest.xctestrun
trap 'kill $watchers 2> /dev/null' EXIT
watch com.example.skyroom.mactest com.example.MacUITests.xctrunner
check "UI tests of a macOS app" 0 "passed MacUITests/testWindowsAndApps()
passed MacUITests/testText()
passed MacUITests/testClicks()
passed MacUITests/testMouseButtons()
passed MacUITests/testDrag()
passed MacUITests/testDragAndDrop()
passed MacUITests/testMovesAndResizesAWindow()
passed MacUITests/testHover()
passed MacUITests/testScroll()
passed MacUITests/testPictures()
passed MacUITests/testMenus()
passed MacUITests/testAlternateItems()
passed MacUITests/testMenuButtonAndDialog()
passed MacUITests/testMenuFilledAsItOpens()
passed MacUITests/testQuits()
passed MacUITests/testPopUpButton()
passed MacUITests/testSheetAndAlert()
passed MacUITests/testWindowWithAWebPage()
passed MacUITests/testWaitsNoLongerThanItMust()
passed MacUITests/testWhatIsCovered()" --jobs 4 --only MacUITests $mac
typeset -A why=(testDropOutsideOfTheApp "dragged something out of its windows, where" testMinimize "the app asked for minimizing a window, which"
  testScrollWithAMenuOpen "a menu is open, and" testHoverWithAMenuOpen "a menu is open, and" testSecondDisplay "takes pictures only of the first display"
  testStatusItem "No matches found for Descendants matching type StatusItem"
  testKeyThatIsMissing 'has no key \"U+F710\"' testShortcutWithoutAKey 'has no key \"é\"' testAlternateItem "Not hittable: MenuItem"
  testArgumentTakenForAFile 'macOS opens what is left as a file: \"CZK\"'
  testItemOfADisabledMenu "Not hittable: MenuItem" testSecondApp "runs one macOS app at a time: terminate com.example.skyroom.mactest")
check "what UI tests can't do in a macOS app" 1 "$(printf 'failed NotSupportedTests/%s()\n' ${(k)why})" --jobs 4 -v --only NotSupportedTests $mac 2> $work/log
again=$(grep "Retrying" $work/log)
[[ -n $again && $again != *(MinimizeWindow|Parcel)* ]] || fail "what SkyRoom refuses is made again, or nothing is: $again
$(tail -40 $work/log)"
grep -A12 "^Main Thread Checker" $work/log && fail "what has to be on the main thread"
grep "XCSynthesizedEventRecord" $work/log && fail "SkyRoom's own log, unasked"
for test in ${(k)why}; do
  said=$(grep "\"NotSupportedTests/$test()\"" $work/out)
  [[ $said == *"$why[$test]"* ]] || fail "the failure of $test doesn't say: $why[$test], but $said"
done
kill $watchers; wait $watchers
for app in com.example.skyroom.mactest com.example.MacUITests.xctrunner; do
  [[ $(grep -c . $work/$app) == 2 ]] || fail "a user would have noticed $app: $(<$work/$app)"
done
left=(${(f)"$(cd $profiles && print -l com.example.(skyroom.mactest|MacUITests.xctrunner)/$PROFILE*(N))"})
[[ $left == com.example.skyroom.mactest/$PROFILE ]] || fail "the data that UI tests leave behind: $left"
[[ $(tail -1 $work/com.example.skyroom.mactest) == samples=*windows=<1-> ]] || fail "nothing was there to notice: $(<$work/com.example.skyroom.mactest)"
fi

# ui <what> <exit status> <options> -- <expected "status test" lines>: these tests
ui() {
  local what=$1 want=$2 only=() options=()
  shift 2
  while [[ $1 != -- ]]; do
    options+=$1
    shift
  done
  shift
  for t in "${@#* }"; do
    only+=(--only ${t%'()'})
  done
  check $what $want "${(F)@}" $options $only build/xctest/SUI.xctestrun
}
if part ui-taps; then
ui "taps and gestures" 1 --jobs 2 -- 'passed SUIUITests/testControlsAreThereOnceTheAppIs()' 'passed SUIUITests/testStepperCounts()' \
  'passed SUIUITests/testToggleSwitches()' 'passed SUIUITests/testRowOpensAndGoesBack()' 'passed SUIUITests/testSwipeFromTheEdgeGoesBack()' \
  'passed SUIUITests/testWaitsNoLongerThanItMust()' 'failed SUIUITests/testFails()'
# what -j names is gone unless it was there before, as is what the app that runs the tests has
of() { skyroom profiles $1 2>&1 | grep -oE "$PROFILE(-[0-9]+)?( |$)" | sort | xargs; }
stepper=(--only SUIUITests/testStepperCounts build/xctest/SUI.xctestrun)
[[ $(of dev.cyan.sui) == $PROFILE ]] || fail "the profiles that --jobs leaves: $(of dev.cyan.sui)"
skyroom test -p $PROFILE-2 $stepper > /dev/null && skyroom test -p $PROFILE --jobs 2 $stepper > /dev/null || fail "tests in a profile of the user's"
[[ $(of dev.cyan.sui) == "$PROFILE $PROFILE-2" ]] || fail "a profile of the user's is gone: $(of dev.cyan.sui)"
[[ -z $(of dev.cyan.SUIUITests.xctrunner) ]] || fail "the data of the app that runs the tests: $(of dev.cyan.SUIUITests.xctrunner)"
fi

if part ui-apps; then
ui "apps that come and go" 0 --jobs 2 -- 'passed SUIUITests/testTabsHaveTheirIdentifiers()' 'passed SUIUITests/testTerminatesAtOnce()' \
  'passed SUIUITests/testBackgroundAndBack()' 'passed SUIUITests/testWebContent()' 'passed SpringBoardTests/testAlertOfTheAppInterrupts()'
fi

if part ui-screen; then
ui "the screen" 0 --jobs 2 -- 'passed SUIUITests/testRotation()' 'passed SUIUITests/testScreenshot()' 'passed SUIUITests/testAppearance()' \
  'passed ScreenshotTests/testScreenOfTheRunnerAsItStarts()'
fi

# one after another: SpringBoard starts for each, and two at once take a busy Mac longer than XCTest waits
if part ui-alerts; then
ui "alerts" 0 -- 'passed SpringBoardTests/testAlertAnsweredThroughSpringBoard()' \
  'passed SpringBoardTests/testAlertAnsweredByAnInterruptionMonitor()'
fi

if part ui-around; then
ui "a banner, an icon, a URL and SpringBoard" 0 -- 'passed SpringBoardTests/testBannerOpensTheApp()' 'passed SpringBoardTests/testIconOnTheHomeScreenOpensTheApp()' \
  'passed SpringBoardTests/testLaunchedSpringBoardShowsTheHomeScreen()' 'passed SpringBoardTests/testURLOpensTheApp()'
fi

# one of each kind of wait that the clock leaves out: for an element, an animation, a gesture, another app, another process
if part jump; then
ui "taps on a clock that jumps" 1 --jobs 2 --clock jump -- 'passed SUIUITests/testStepperCounts()' 'passed SUIUITests/testSwipeFromTheEdgeGoesBack()' \
  'passed SUIUITests/testRotation()' 'passed SUIUITests/testBackgroundAndBack()' 'passed SUIUITests/testWebContent()' 'failed SUIUITests/testFails()' \
  'passed SUIUITests/testTextThatAPageAddsLater()' 'passed SUIUITests/testWaitsNoLongerThanItMust()' \
  'passed SUIUITests/testFindsWhatComesShortlyBeforeTheTimeout()'
python3 -c '
import json, sys
[took] = [r["duration"] for r in map(json.loads, open(sys.argv[1])) if r.get("test") == "SUIUITests/testFails()"]
sys.exit(took > 60)' $work/out || fail "a clock that ran ahead while XCTest slept after a launch"
PAGE=1 check "a page in a test inside the app, on a clock that jumps" 0 "passed LegacyTests/testTextThatAPageAddsLater()" --clock jump \
  --only LegacyTests/testTextThatAPageAddsLater build/xctest/SUI.app
fi

if part jump-around; then
ui "a banner on a clock that jumps" 0 --clock jump -- 'passed SpringBoardTests/testBannerOpensTheApp()'
# alone: the location is that of all processes of a run, and cleared when one of them ends
check "a location on a clock that jumps" 0 "passed SUIUITests/testLocation()" --clock jump --only SUIUITests/testLocation build/xctest/SUI.xctestrun
fi

if part ui-location; then
check "a location" 0 "passed SUIUITests/testLocation()" --only SUIUITests/testLocation build/xctest/SUI.xctestrun
fi

# the first keyboard of a profile takes a busy Mac longer than XCTest or a clock that jumps waits
# a server of its own: of two apps that type at once, kbd corrects neither
if part ui-keyboard; then
check "the keyboard" 0 'passed SUIUITests/testKeyboard()
passed SUIUITests/testTextFieldTakesText()' --only SUIUITests/testKeyboard --only SUIUITests/testTextFieldTakesText build/xctest/SUI.xctestrun
check "the keyboard on a clock that jumps" 0 "passed SUIUITests/testKeyboard()" --clock jump --only SUIUITests/testKeyboard build/xctest/SUI.xctestrun
check "a keyboard that is slow, and one that never answers" 1 "passed SlowKeyboardTests/testTapWaitsForItsLetter()
failed SlowKeyboardTests/testTapFailsWithoutItsLetter()" --clock jump --only SlowKeyboardTests build/xctest/SUI.xctestrun
grep -q "Timed out while synthesizing event" $work/out || fail "why a tap failed whose letter never came"
fi

if part ui-other; then
check "confined UI tests" 0 "passed SUIUITests/testBackgroundAndBack()" --sandbox --only SUIUITests/testBackgroundAndBack build/xctest/SUI.xctestrun
check "a UI test runner without an .xctestrun file" 0 "passed SUIUITests/testScreenshot()" \
  --only SUIUITests/testScreenshot --attachments $work/attachments --app build/xctest/SUI.app build/xctest/SUIUITests-Runner.app
python3 -c '
import json, struct, sys
[kept] = [a for a in json.loads(open(sys.argv[1]).readline())["attachments"] if a["name"] == "The app"]
width, height = struct.unpack(">II", open(kept["path"], "rb").read()[16:24])
sys.exit(not 0 < width < height)' $work/out || fail "a screenshot a test attached"
unsigned=build/xctest/unsigned$RUNTIME_VERSION/SUIUITests-Runner.app   # always there: SkyRoom keeps a copy for each path
rm -rf $unsigned && ditto build/xctest/SUIUITests-Runner.app $unsigned && rm -r $unsigned/_CodeSignature
cp "$(xcrun -sdk iphonesimulator --show-sdk-platform-path)/Developer/Library/Xcode/Agents/XCTRunner.app/XCTRunner" $unsigned/SUIUITests-Runner
check "a UI test runner built with signing off" 0 "passed SUIUITests/testStepperCounts()" \
  -v --only SUIUITests/testStepperCounts --app build/xctest/SUI.app $unsigned 2> $work/verbose
[[ $(< $work/verbose) == *"Tap "* ]] && ! grep -E "implemented in both|XCSynthesizedEventRecord" $work/verbose || fail "what -v prints of a UI test"
fi

(( failures )) && { print "$failures failed"; exit 1; }
print "all passed"
