#!/bin/zsh
# `skyroom test --coverage` (docs/xctest.md): which changed lines it says no test ran, in a project made here.
# check: parts=ios,ui,mac any-runtime=mac macos=mac timeout=300 covers=src/host/skyroom/test/coverage
cd $TMP
TMP=$PWD:A
failures=0
export GIT_CEILING_DIRECTORIES=$TMP:h   # the checkout
# build <sdk> <target> <bundle> <sources>, as xcodebuild does with -enableCodeCoverage YES
build() {
  local platform=$(xcrun -sdk $1 --show-sdk-platform-path)/Developer plugins=$(dirname $(xcrun -f swiftc))/../lib/swift/host/plugins/testing
  xcrun -sdk $1 swiftc -target $2 -Onone -g -swift-version 5 -F $platform/Library/Frameworks -I $platform/usr/lib -L $platform/usr/lib -plugin-path $plugins \
    -profile-generate -profile-coverage-mapping -parse-as-library -suppress-warnings ${@:4} -o $3 && codesign -s - -f $3 2> /dev/null || { print "FAIL the build"; exit 1; }
}
# says <what> <exit status> <expected> <arguments>: from the line on coverage up to the count of the tests
says() {
  local got exit
  skyroom test -p $PROFILE --coverage ${@:4} > out 2>&1
  exit=$?
  got=$(sed -nE '/^(Tests ran|skyroom: (this|fatal|cannot))/,/^$/p' out)
  if [[ $exit == $2 && $got == $3 ]]; then
    print "ok   $1"
  else
    print "FAIL $1: exit status $exit, expected $2"
    diff <(print -r -- $3) <(print -r -- $got) || cat out
    (( failures++ ))
  fi
}

if [[ ${PART:-ui} == ui ]]; then
  ditto $ROOT/build/xctest/SUI.app SUI.app
  cp $ROOT/tests/apps/swiftui/SUI.swift .
  build iphonesimulator arm64-apple-ios17.0-simulator SUI.app/SUI SUI.swift
  codesign -s - -f SUI.app 2> /dev/null
  skyroom test -p $PROFILE --coverage --json --sandbox --app SUI.app --only SUIUITests/testTerminatesAtOnce $ROOT/build/xctest/SUIUITests-Runner.app > out || cat out
  python3 -c '
import json, sys
file, = json.loads(open("out").readlines()[-1])["summary"]["coverage"]["files"]
sys.exit(not (file["file"] == "SUI.swift" and 0 < file["run"] < file["lines"]))' && print "ok   an app that its test ends" || { print "FAIL the lines of an app that its test ends"; cat out; exit 1; }
  [[ -n $PART ]] && exit
fi

mkdir -p Kit Tests
cat > Kit/Grade.swift <<'S'
func grade(_ ascent: Int) -> String {
  return "easy"
}

func untouched() -> Int {
  return 1
}
S
cat > Tests/GradeTests.swift <<'S'
import XCTest

final class GradeTests: XCTestCase {
  func test1Crashes() {
    if grade(2000) == "hard" {
      fatalError("on purpose")
    }
  }
  func test2Hangs() {
    while grade(700) == "medium" {
      usleep(1000)
    }
  }
  func test3Passes() {
    XCTAssertEqual(grade(1), "easy")
  }
}
S
sdk=iphonesimulator target=arm64-apple-ios17.0-simulator bundle=Grade.xctest binary=Grade.xctest/Grade info=Grade.xctest/Info.plist
if [[ $PART == mac ]]; then
  sdk=macosx target=arm64-apple-macos14.0 binary=Grade.xctest/Contents/MacOS/Grade info=Grade.xctest/Contents/Info.plist
fi
mkdir -p ${binary:h}
sed 's/UnitTests/Grade/' $ROOT/tests/xctest/UnitTests.plist > $info
make_tests() { build $sdk $target $binary -emit-library -Xlinker -bundle -module-name Grade "$@" $TMP/Kit/Grade.swift $TMP/Tests/GradeTests.swift; }

make_tests
says "no git" 0 "Tests ran 2 of the 4 lines of code
  Kit/Grade.swift: 2 of 4" --only GradeTests/test3Passes $bundle
grep -q "^skyroom: git can't tell what has changed, .*: fatal: not a git repository" out || { print "FAIL why it is about all lines"; (( failures++ )); }
says "a commit without git" 1 "skyroom: fatal: not a git repository (or any of the parent directories): .git" --since HEAD $bundle

# commit: all of Kit and Tests on top of main
commit() {
  python3 -c '
import pathlib, sys
print("commit refs/heads/main\ncommitter test <> 0 +0000\ndata 0")
print(sys.argv[1])
for file in [*pathlib.Path("Kit").iterdir(), *pathlib.Path("Tests").iterdir()]:
    print(f"M 100644 inline {file}\ndata {file.stat().st_size}\n{file.read_text()}")' "$1" | git fast-import --quiet && git read-tree main
}
git init -q -b main . && print "/*\n!/Kit\n!/Tests" > .git/info/exclude && commit "" || exit 1
python3 - <<'S'
path = "Kit/Grade.swift"
text = open(path).read()
open(path, "w").write(text.replace('  return "easy"\n', '''  if ascent > 1000 {
    return \"hard\"
  }
  if ascent > 500 {
    // neither

    return \"medium\"
  }
  return "easy"
'''))
S
cat > "Kit/Nový soubor.swift" <<'S'
func added() -> [Int] {
  [
    1
  ]
}
S
print "func elsewhere() {}" > Kit/Left.swift
make_tests $TMP/Kit/Nový*.swift
added="  Kit/Nový soubor.swift:1-3  func added() -> [Int] {"
left="  Kit/Left.swift isn't in this build, or has no code"
passing="Tests ran 2 of the 6 changed lines of code, but not:
  Kit/Grade.swift:3  return \"hard\"
  Kit/Grade.swift:8  return \"medium\"
$added"
says "a test that passes" 0 "$passing
$left" --only GradeTests/test3Passes $bundle
says "a test that crashes" 1 "Tests ran 2 of the 6 changed lines of code, but not:
  Kit/Grade.swift:5-8  if ascent > 500 {
$added
$left" --only GradeTests/test1Crashes $bundle
says "a test that the limit ends" 1 "Tests ran 3 of the 6 changed lines of code, but not:
  Kit/Grade.swift:3  return \"hard\"
$added
$left" --timeout 3 --only GradeTests/test2Hangs $bundle
says "all of them, in two processes" 1 "Tests ran 4 of the 6 changed lines of code, but not:
$added
$left" --timeout 3 --jobs 2 $bundle
commit "from refs/heads/main^0"
says "nothing new" 0 "Tests ran 0 of the 0 changed lines of code" --only GradeTests/test3Passes $bundle
says "since a commit" 0 "$passing
$left" --since HEAD~1 --only GradeTests/test3Passes $bundle
touch -t 203801010000 Kit/Grade.swift
says "a file that changed after the build" 0 "$passing
  Kit/Grade.swift changed after the build, so its lines may be wrong: build again
$left" --since HEAD~1 --only GradeTests/test3Passes $bundle
mkdir -p Build/Products Build/Intermediates.noindex/XCBuildData && cp -R $bundle Build/Products && touch -t 203802010000 Build/Intermediates.noindex/XCBuildData/build.db
says "a file that the next build found to make no difference" 0 "$passing
$left" --since HEAD~1 --only GradeTests/test3Passes Build/Products/$bundle

print "static inline int Twice(int n) {\n  return n;\n}" > Kit/Read.h
print "#include \"Read.h\"\nint Read(int *out) {\n  return 1;\n}" > Kit/Read.c
commit "from refs/heads/main^0"
print "static inline int Twice(int n) {\n  return 2 * n;\n}" > Kit/Read.h
print "#include \"Read.h\"\nint Read(int *out) {\n  *out = Twice(7);  // caf\xe9 \xcd\xc0\xc4\xce \xcf\xd0\xce\xc2\xc5\xd0\xc8\xd2\xdc\n  return 0;\n}" > Kit/Read.c
xcrun -sdk $sdk clang -target $target -fprofile-instr-generate -fcoverage-mapping -c $TMP/Kit/Read.c -o Read.o && make_tests Read.o
says "C, a header and words that aren't UTF-8" 0 "Tests ran 0 of the 3 changed lines of code, but not:
  Kit/Read.c:3-4  *out = Twice(7);  // café ÍÀÄÎ ÏÐÎÂÅÐÈÒÜ
  Kit/Read.h:2  return 2 * n;" --only GradeTests/test3Passes $bundle
says "a build that counts nothing" 1 "skyroom: this build doesn't count which lines run. Build it with -enableCodeCoverage YES" $ROOT/build/xctest/UnitTests.xctest
exit $failures
