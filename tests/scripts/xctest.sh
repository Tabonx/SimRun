#!/bin/zsh
# xctest.sh — `simrun test` (docs/xctest.md) on the bundles in build/xctest: each test must end as it is meant to.
# Needs `make core test-bundles`. Runs in this checkout's sandbox unless SIMRUN is set. Exits 1 if anything differs.
#
#   tests/scripts/xctest.sh          everything
#   tests/scripts/xctest.sh unit     without the UI tests, which take a minute
cd "${0:A:h}/../.." || exit 2
SIMRUN=${SIMRUN:-tools/sandbox}
work=$(mktemp -d)
failures=0
fail() { print "FAIL $*"; (( failures++ )); }

# check <what> <exit status> <expected "status test" lines> <arguments>
check() {
  local what=$1 want=$2 expected=$3 got exit
  shift 3
  $SIMRUN test -p xctest-check --json "$@" > $work/out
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
failed StoppedTests/test1StopsAtItsFirstFailure()
passed StoppedTests/test2RunsAfterwards()
passed ModernTests/passes()
failed ModernTests/fails()
skipped ModernTests/skips()
failed ModernTests/takes(number:)
failed ModernTests/takesInOrder(number:)
expected failure ModernTests/knownIssue()
passed outsideOfASuite()'
bundle=build/xctest/UnitTests.xctest

check "a test bundle on its own" 1 "$own
skipped DeadlyTests/test2Hangs()
skipped LegacyTests/testWindowOfTheHost()
failed XCTestRunTests/testTakesItsArgumentsAndEnvironment()" $bundle
check "an app's tests" 1 "$own
skipped DeadlyTests/test2Hangs()
passed LegacyTests/testWindowOfTheHost()
failed XCTestRunTests/testTakesItsArgumentsAndEnvironment()" build/xctest/SUI.app
check "an .xctestrun file: its arguments, environment and skipped tests" 1 "$own
passed LegacyTests/testWindowOfTheHost()
passed XCTestRunTests/testTakesItsArgumentsAndEnvironment()" --only UnitTests build/xctest/SUI.xctestrun
check "two processes" 1 "$own
skipped DeadlyTests/test2Hangs()
skipped LegacyTests/testWindowOfTheHost()
failed XCTestRunTests/testTakesItsArgumentsAndEnvironment()" --jobs 2 --junit $work/junit.xml $bundle
python3 -c '
import sys, xml.etree.ElementTree as x
s = x.parse(sys.argv[1]).getroot()[0]
sys.exit((s.get("tests"), s.get("failures"), s.get("skipped"), len(s)) != ("20", "8", "4", 20))' $work/junit.xml || fail "the JUnit report"
HANG=1 check "a test that hangs" 1 "timed out DeadlyTests/test2Hangs()
passed DeadlyTests/test3RunsAfterACrash()" --timeout 5 --only DeadlyTests --skip DeadlyTests/test1Crashes $bundle
check "tests by name" 0 "passed LegacyTests/testPasses()
passed ModernTests/passes()
passed outsideOfASuite()" -o LegacyTests/testPasses -o "UnitTests/ModernTests/passes()" -o outsideOfASuite $bundle
check "no test by that name" 1 "" --only Nothing $bundle
check "--list" 0 "listed DeadlyTests/test1Crashes()
listed DeadlyTests/test3RunsAfterACrash()" --list --only DeadlyTests --skip DeadlyTests/test2Hangs $bundle
$SIMRUN test -p xctest-check --only DeadlyTests/test1Crashes $bundle | grep -q "UnitTests.swift:[0-9]*: Fatal error: crash on purpose" || fail "what a crashed test printed"
$SIMRUN test -p xctest-check --only LegacyTests/testFails $bundle | grep -q 'tests/xctest/UnitTests.swift:[0-9]*: XCTAssertEqual failed: ("2") is not equal to ("3") - sum' || fail "a failure's place"

if [[ $1 != unit ]]; then
  check "UI tests" 1 "passed SUIUITests/testStepperCounts()
passed SUIUITests/testTextFieldTakesText()
passed SUIUITests/testToggleSwitches()
passed SUIUITests/testRowOpensAndGoesBack()
passed SUIUITests/testSwipeFromTheEdgeGoesBack()
passed SUIUITests/testBackgroundAndBack()
passed SUIUITests/testRotation()
passed SUIUITests/testScreenshot()
failed SUIUITests/testFails()" --app build/xctest/SUI.app build/xctest/SUIUITests-Runner.app
fi

(( failures )) && { print "$failures failed"; exit 1; }
print "all passed"
