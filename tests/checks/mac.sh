#!/bin/zsh -f
# check: own-server=runs,alone parts=runs,refused,alone any-runtime macos
# check: covers=src/mac/platform.m,src/mac/bundle.m,src/mac/mac,src/script/context.m,src/host/skyroomd/server/mac.m,src/host/skyroomd/apps/appinfo,src/host/skyroomd/apps/maccopy
# check: covers=tests/apps/mactest/
# A macOS app from `skyroom run` to its end, as an agent has it: what the commands answer, a crash, and what is refused (docs/macos.md).
fail() { echo "FAIL $1"; cat $TMP/out; tail -20 $SKYROOMD_LOG; exit 1; }
says() { grep -qF -- "$1" $TMP/out || fail "$2 doesn't say \"$1\""; }
start() { skyroom run --detach --headless --mute "$@" > $TMP/out 2>&1; }
# the folders a server or an app has taken, and keeps from others
folders() { lsof -a -p $1 -Fn | sed -n 's,^n\(.*skyroom.*\.mac/run-[0-9]*\)\.lock$,\1,p'; }
server_pid() { skyroom status --json | answer '["pid"]'; }
app_pid() { skyroom list --json | answer '["apps"][0]["pid"]'; }
answer() { python3 -c "import json, sys; print(json.load(sys.stdin)$1)"; }

runs() {
  app=$APPS/MacTest.app
  start $app || fail "launch"
  server=$(server_pid)
  for text in "MacTest is running: pid" "runs without: extensions and XPC services" Service.xpc; do says $text "run"; done
  skyroom list --json > $TMP/out
  says '"platform":"macOS"' "list"; says '"device":"Mac"' "list"
  skyroom eval MacTest 'console.log("told"); await app.waitForIdle(); return { a: [1, "b"] }' > $TMP/out 2>&1 || fail "eval"
  says told "eval"; says '"b"' "eval"
  skyroom eval MacTest 'throw new Error("no such thing")' > $TMP/out 2>&1; (( $? == 1 )) || fail "status of a script that throws"
  says "no such thing" "eval"
  skyroom eval MacTest --timeout 1 'await sleep(20000)' > $TMP/out 2>&1; (( $? == 5 )) || fail "status of a script that timed out"
  skyroom eval MacTest --timeout 1 'for (;;) {}' > $TMP/out 2>&1; (( $? == 5 )) || fail "status of a script that never awaits"
  # LaunchServices would read through its whole database each time, for most of the launch
  skyroom eval MacTest "return objc.send('Probe', 'asksAboutItself')" > $TMP/out 2>&1; says "no, at once" "what LaunchServices knows of the app"
  # web content runs in processes of WebKit's, which the sandbox has to leave to it
  skyroom eval MacTest "objc.send(objc.send('NSBundle', 'bundleWithPath:', '/System/Library/Frameworks/WebKit.framework'), 'load');
    const web = objc.send(objc.send('WKWebView', 'alloc'), 'init');
    objc.send(web, 'loadHTMLString:baseURL:', '<title>page</title><script>document.title += 1 + 1</script>', null);
    while (objc.send(web, 'title') != 'page2') await sleep(50);" > $TMP/out 2>&1 || fail "a web view"
  # a text field with the keyboard's focus: AppKit has a service of macOS for it, and could ask for that one without end
  skyroom eval MacTest "const window = objc.send(objc.send(objc.send('NSApplication', 'sharedApplication'), 'windows'), 'firstObject');
    const field = view => objc.send(view, 'isKindOfClass:', objc.send('NSTextField', 'class')) && objc.send(view, 'isEditable') ? view
      : [...objc.send(view, 'subviews')].map(field).find(Boolean);
    objc.send(window, 'makeFirstResponder:', field(objc.send(window, 'contentView')));
    await sleep(2000);
    return String(objc.send(objc.send(window, 'firstResponder'), 'isKindOfClass:', objc.send('NSTextView', 'class')))" > $TMP/out 2>&1
  [[ $(<$TMP/out) == true ]] || fail "focus a text field"
  skyroom logs MacTest > $TMP/out
  (( $(grep -c . $TMP/out) < 50 )) || fail "the log fills up"
  start $app && fail "two in one profile"
  says "already running in profile default" "run"

  # what works only with iOS apps so far
  skyroom eval MacTest 'app.clock.now()' > $TMP/out 2>&1 && fail "app.clock.now() works"
  says "macOS app" "app.clock.now()"; says "iOS apps so far" "app.clock.now()"
  skyroom screenshot MacTest $TMP/a.png > $TMP/out 2>&1 && [[ -s $TMP/a.png ]] || fail "screenshot"
  start -p other --device "iPhone 17" --clock 10 $app && fail "run with options of iOS"
  says "--clock" "run"; says "--device" "run"

  # how it ends
  skyroom logs MacTest > $TMP/out || fail "logs"
  says "runs without extensions" "logs"
  skyroom quit MacTest || fail "quit"
  skyroom logs MacTest > $TMP/out 2>&1
  says quitting "logs"; says "was quit" "logs"
  skyroom relaunch MacTest > $TMP/out 2>&1 || fail "relaunch one that has ended"
  skyroom eval MacTest "objc.send('Probe', 'refuseToQuit')" > /dev/null
  skyroom quit MacTest > $TMP/out 2>&1 || fail "quit one that refuses"
  MACTEST_HANG=1 start --timeout 3 $app; (( $? == 5 )) || fail "status of one that hangs at its start"
  says "hasn't finished launching within 3 s" "run"
  for profile in default other; do skyroom run --detach --headless --mute -p $profile $app > $TMP/$profile & done; wait
  (( $(folders $server | sort -u | wc -l) == 2 )) || fail "launch two at once: $(folders $server) $(<$TMP/default) $(<$TMP/other)"
  copy=$(folders $(app_pid))
  [[ -d $copy/MacTest.app ]] || fail "the app doesn't keep its folder: $copy"
  skyroom quit MacTest -p other || fail "quit one of two"
  skyroom eval MacTest "objc.send('Probe', 'hang')" > /dev/null
  skyroom quit MacTest > $TMP/out 2>&1 || fail "quit one that hangs"

  # with an executable name of its own, as macOS stops at 25 reports for one; it makes only a few at a time (tests/checks/crash.sh)
  cp -Rc $app $TMP/MacTest.app && mv $TMP/MacTest.app/Contents/MacOS/{MacTest,MacTest$$} &&
    plutil -replace CFBundleExecutable -string MacTest$$ $TMP/MacTest.app/Contents/Info.plist &&
    codesign -s - -f --preserve-metadata=entitlements $TMP/MacTest.app 2> /dev/null || fail "rename the executable"
  trap 'rm -f ~/Library/Logs/DiagnosticReports/MacTest$$-*.ips(N)' EXIT
  for (( try = 1; try <= 4; try++ )); do
    start $TMP/MacTest.app || fail "launch once more"
    pid=$(skyroom list --json | answer '["apps"][0]["pid"]')
    skyroom eval MacTest --video $TMP/crash.mp4 "objc.send('Probe', 'openWindow:', 'controls'); await sleep(1000); objc.send('Probe', 'crash'); await sleep(20000)" > /dev/null 2>&1
    for i in {1..150}; do skyroom crash $pid > $TMP/out 2>&1 && break; sleep 0.2; done
    grep -q "macOS wrote no crash report" $TMP/out || break
    made=(~/Library/Logs/DiagnosticReports/MacTest$$-*.ips(N))
    (( $#made )) && fail "a crash report that is there wasn't found: $made"
    echo "again: macOS made no crash report"
  done
  says "crashed: " "skyroom crash"; says "MacTest.swift" "skyroom crash"
  grep -q moov $TMP/crash.mp4 || fail "a film of a crash"
  skyroom eval MacTest 1 > $TMP/out 2>&1; (( $? == 6 )) || fail "status of eval after a crash"
  MACTEST_CRASH=1 start $app; (( $? == 6 )) || fail "status of a crash at launch"
  says "asked to crash at launch" "run"
  MACTEST_CRASH=1 skyroom run --headless --mute $app > $TMP/out 2>&1; (( $? > 128 )) || fail "status of an attached crash"

  # the next run takes the copy of the last one, unless a file of the app or of the copy has changed
  local again=$'Zpr\u00e1vy.app'   # in a folder the letter is two characters
  cp -Rc $app $TMP/$again
  copied() {   # <what the copy has to say>: sets $copy and $made
    start $TMP/$again || fail "launch a copy that says $1"
    copy=$(folders $(app_pid))/$again/Contents
    skyroom quit MacTest || fail "quit"
    made=$(stat -f %i $copy/MacOS/MacTest)
    [[ $(<$copy/Resources/said) == $1 ]] || fail "the copy says $(<$copy/Resources/said), not $1"
  }
  say() { print $1 > $TMP/$again/Contents/Resources/said; touch -r $app $TMP/$again/Contents/Resources/said; }   # at no other time
  mkdir $TMP/$again/Contents/Resources
  say first
  copied first; before=$made
  touch $copy/../../beside
  copied first; [[ $made == $before ]] || fail "a copy of an app that hasn't changed was made again"
  [[ ! -e $copy/../../beside ]] || fail "a run finds what the last one left beside its copy"
  say second
  copied second
  print spoiled > $copy/Resources/said
  copied second
  for i in {1..50}; do (( $(folders $server | sort -u | wc -l) <= 2 )) && break; sleep 0.1; done
  (( $(folders $server | sort -u | wc -l) <= 2 )) || fail "copies pile up: $(folders $server)"
  start $TMP/$again || fail "launch an app that leaves a program running"
  before=$(folders $(app_pid))/$again/Contents
  [[ $(skyroom eval MacTest "return objc.send('Probe', 'leaveASleepingProgram')") == 0 ]] || fail "start a program"
  skyroom quit MacTest || fail "quit"
  copied second; [[ $copy != $before ]] || fail "a run is in a folder where a program of the last one still runs"
}

refused() {
  variant() {   # <name> <flags for clang>: MacTest with another executable
    cp -Rc $APPS/MacTest.app $TMP/$1.app
    print 'int main(void) { return 0; }' > $TMP/main.c
    xcrun --sdk macosx clang $TMP/main.c -o $TMP/$1.app/Contents/MacOS/MacTest ${@:2} > $TMP/out 2>&1 || fail "compile $1"
  }
  refuses() {   # <app> <what it says>
    start -p $PROFILE $1; (( $? == 7 )) || fail "status for $1"
    says $2 $1
  }
  variant intel -arch x86_64; refuses $TMP/intel.app "no arm64 slice"
  variant restricted -Wl,-sectcreate,__RESTRICT,__restrict,/dev/null; refuses $TMP/restricted.app "__RESTRICT"
  variant for-apple -arch arm64e; refuses $TMP/for-apple.app "arm64e"
  variant newer -mmacosx-version-min=99.0; refuses $TMP/newer.app "requires macOS 99.0 or later"
  variant catalyst -target arm64-apple-ios17.0-macabi; refuses $TMP/catalyst.app "Mac Catalyst"
  variant missing; plutil -replace CFBundleExecutable -string Missing $TMP/missing.app/Contents/Info.plist; refuses $TMP/missing.app "executable"
  cp -Rc $APPS/MacTest.app $TMP/helper.app; cp $TMP/helper.app/Contents/MacOS/{MacTest,helper}
  refuses $TMP/helper.app/Contents/MacOS/helper "is a program inside a macOS app"
  refuses /bin/ls "is a macOS program and no app"
  variant exits; start -p $PROFILE $TMP/exits.app; (( $? == 6 )) || fail "status for an app that exits at once"
  skyroom list | grep -q $PROFILE && fail "one of them runs"
  start -p $PROFILE $APPS/MacTest.app/Contents/MacOS/MacTest || fail "named by its executable"
  skyroom quit MacTest -p $PROFILE
}

# Without an iOS runtime, and when SkyRoom is killed: the app ends, and the next SkyRoom removes its copy, not before.
alone() {
  skyroom stop > /dev/null
  export SKYROOM_RUNTIME_ROOT=/nowhere
  start $APPS/MacTest.app || fail "launch without an iOS runtime"
  start $APPS/Hello.app && fail "launched an iOS app without a runtime"
  server=$(server_pid) pid=$(app_pid)
  copy=$(folders $pid)
  [[ -d $copy ]] || fail "no copy, so this checked nothing"
  (
    export SKYROOMD_SOCKET=$TMP/second.sock SKYROOM_DATA=$TMP/second SKYROOMD_LOG=$TMP/second.log
    start $APPS/MacTest.app || fail "launch with another SkyRoom"
    other=$(folders $(app_pid))
    skyroom stop > /dev/null
    [[ $other == *.mac/run-* && $other != $copy ]] || fail "two SkyRooms in one folder: $copy, $other"
  ) || exit 1
  touch $copy/ours   # another SkyRoom may take the folder as soon as it is free
  kill -STOP $pid   # so that it outlives SkyRoom
  kill -9 $server
  start $APPS/MacTest.app || fail "launch after SkyRoom was killed"
  [[ $(folders $(app_pid)) != $copy && -d $copy/MacTest.app ]] || fail "the folder of an app that still runs was taken"
  kill -CONT $pid
  for i in {1..100}; do kill -0 $pid 2> /dev/null || break; sleep 0.1; done
  kill -0 $pid 2> /dev/null && fail "the app outlived SkyRoom"
  skyroom stop > /dev/null
  start $APPS/Hello.app   # only a server: an app would take the folder for its own copy
  for i in {1..50}; do [[ ! -e $copy/ours ]] && break; sleep 0.1; done
  [[ ! -e $copy/ours ]] || fail "its copy is still there"
  cp -Rc $APPS/MacTest.app $TMP/MacTest.app
  start $TMP/MacTest.app || fail "launch once more"
  copy=$(folders $(app_pid))
  touch $copy/ours
  skyroom quit MacTest || fail "quit"
  skyroom stop > /dev/null
  for i in {1..50}; do [[ ! -e $copy/ours ]] && break; sleep 0.1; done
  [[ ! -e $copy/ours ]] || fail "SkyRoom left a copy as it was stopped"

  # an app with a folder that can't be written to leaves its copy
  start $TMP/MacTest.app || fail "launch for the last time"
  copy=$(folders $(app_pid))
  mkdir $copy/kept && touch $copy/kept/file && chmod 555 $copy/kept || fail "$copy is gone"
  trap 'chmod 755 $copy/kept; rm -rf $copy' EXIT
  skyroom quit MacTest || fail "quit"
  start $TMP/MacTest.app || fail "launch beside a copy that can't be deleted"
  [[ -f $copy/kept/file && $(folders $(app_pid)) != $copy ]] || fail "the copy was deleted, so this checked nothing"
}
$PART
echo ok
