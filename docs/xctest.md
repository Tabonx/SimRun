# Running tests: `simrun test`

`simrun test` runs a project's XCTest, Swift Testing and XCUITest tests without a booted simulator. It takes what
`xcodebuild build-for-testing` builds:

```bash
xcodebuild build-for-testing -scheme MyApp -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData
simrun test build/DerivedData/Build/Products/*.xctestrun                    # every target, as the scheme says
simrun test -j 4 --clock jump build/DerivedData/Build/Products/*.xctestrun  # the same, sooner (see Skipping the waits)
simrun test build/DerivedData/Build/Products/Debug-iphonesimulator/MyApp.app   # the tests in the app's PlugIns
simrun test --app MyApp.app MyAppUITests-Runner.app                         # UI tests
simrun test Package.xctest                                                  # a bundle without an app
```

`simrun test --help` lists the options.

- An `.xctestrun` file brings its environment, arguments, and selected and skipped tests. A selection by tags
  is not followed.
- Tests are named as xcodebuild names them: `Target`, `Suite`, `Suite/test` or `Target/Suite/test`. `()` can be left
  out.
- A failure is printed with its file and line. A test that crashes is printed with what the app printed during it, and
  a new process goes on with the tests after it.
- `-v` prints what the tests and the app under test print, also when a test passes, as it comes: between XCTest's and
  Swift Testing's own lines for the start and the end of each test. With `--json` it goes to stderr. Swift Testing
  tests run at once unless `--serial` is given, so their output mixes.
- When several Swift Testing tests ran at once as the process crashed, they run again one by one to find which did it.
- `--timeout` ends a test that takes longer (120 s by default). Apart from that the app gets two minutes to start, or as long as
  `--timeout` if that is longer.
- `-j 4` divides a target's tests among four processes, each with a profile of its own. `-p a -p b` names the
  profiles. A suite stays in one process unless it is larger than a process's share.
- The profile is `test` unless `-p` says otherwise, so tests don't touch the app's usual data.
- `--sandbox` confines the tests and the app they test ([isolation.md](isolation.md)). They can't write next to their
  bundle then.
- The exit status is 0 when all tests passed, 1 when one failed or none ran, and 2 for wrong arguments.
- `--json` prints one object per finished test, and a `summary` last. `--junit` writes a JUnit report.

`make check CHECK=xctest` checks all of this on the bundles in `tests/xctest`.

## Skipping the waits

`--clock jump` leaves out the time in which the tests and the app only wait: `waitForExistence`'s second before its first
look, the second XCTest sleeps after each launch, animations, `Task.sleep`. The tests see every second of it, so
durations and timeouts read as without it ([determinism.md](determinism.md#on-a-clock-that-jumps)).

```bash
simrun test --clock jump --record api.har --replay api.har MyApp.xctestrun   # and the network answers once
```

Epoch's 23 UI tests take 153 s instead of 292 s, with the same results (`-j 2`, load 10 to 25). One of them, which rates a
movie, takes 7.3 s instead of 19.7 s with its network answered from a file.

- A launch, the end of an app and a screenshot are awaited in real time, and so is the network.
- A test that waits for a WebSocket, Network.framework, a script in a web page or another process than the app under test may give up early.

## How the tests run

XCTest reports everything it knows only to Xcode, through a session that testmanagerd brokers. SimRun plays both.
`simrun test` inserts `xctest.dylib` (`src/sim/shims/xctest`) into the process the tests run in:

| Tests | Process | Loaded by |
|---|---|---|
| hosted by an app | the app | Xcode's `libXCTestBundleInject.dylib` |
| without an app | the platform's `Library/Xcode/Agents/xctest` | itself |
| UI tests | the target's `…-Runner.app` | itself |

The frameworks (XCTest, Testing, XCUIAutomation) are the installed Xcode's, found with `DYLD_FRAMEWORK_PATH`.

- `ide.m` is Xcode. It hands XCTest the configuration, asks for the list of tests, and tells it which to run. Results
  go to `simrun test` as lines of JSON over a FIFO, each before the test goes on, so a crash loses nothing.
- `daemon.m` is testmanagerd, as an object with NSXPCConnection's methods. Nothing leaves the process.
- XCTest ends the process of a test that fails with `continueAfterFailure = false` with status 75. `simrun test` starts
  another for the rest.

The protocols are the ones of Xcode 27.3 (`XCTMessagingChannel_*` in XCTestCore and XCUIAutomation). A selector that
XCTest no longer has ends the run with an error that names it.

## UI tests

The runner launches the app through SimRun's socket, like `simrun run`, with one end of a socket pair as its standard
input. `xctest.dylib` in the app (`target.m`) serves the runner over it (`peer.m`).

| Request | Answered by |
|---|---|
| launch, activate, terminate, state | simrund, and the app's end of the socket |
| snapshots, attributes, actions | the app's accessibility server, over Mach, as in testmanagerd |
| queries, waiting for idle | XCTAutomationSupport in the app |
| taps, drags, typing | app.dylib's `hid` and `textinput`, at the times the event record says |
| Home, opening a URL, locations | app.dylib's `system` |
| rotation, appearance | app.dylib's `settings` |
| screenshots | simrund; the part asked for and its orientation: `screenshot.m` |
| SpringBoard's elements | XCTAutomationSupport in the app's SpringBoard, by way of the app |

- **Accessibility across processes.** A web view's content is in another process, and its elements come from there.
  Each process checks in its accessibility port with launchd as a per-process service, which simns keeps by process
  ID ([simns.md](simns.md)). The app starts with accessibility on (`SIMRUN_ACCESSIBILITY`, app.dylib's
  `accessibility` module). No setting shared with other apps changes.
  Tests wait until UIKit has loaded it (`-[AXCodeLoader isInitialLoadFinished]`): before, a stepper has no buttons.
- **The client.** UIKit gives XCTest more than others: every identifier, and elements inside other elements as
  hittable. AXRuntime tells it who asks by the name of the process, testmanagerd, so the runner and the app say so
  themselves (`AXOverrideRequestingClientType(2)`, `_AXSetRequestingClient(2)`).
- **Coordinates.** XCTest works in the upright screen's coordinates. SpringBoard converts them for a rotated scene, so
  `target.m` does.
- **Screenshots** are parts of the portrait display with an orientation, as testmanagerd's are. In landscape
  `app.screenshot()` cuts the app off, because XCTest asks for a landscape rectangle. `XCUIScreen.main.screenshot()` is whole.
- **The device.** `XCUIDevice`'s orientation and appearance are settings of the app ([fidelity.md](fidelity.md)). An app
  launched later starts with them. No hardware keyboard is attached, so the on-screen one comes up.
- **One app in front.** Launching or activating an app sends the one before to the background.
- **SpringBoard.** The apps run with `springboard=on` ([springboard.md](springboard.md)).
  `XCUIApplication(bundleIdentifier: "com.apple.springboard")` is the one of the app last in front. It starts when the app
  or the test first needs it, and ends with the app. Until then XCTest knows it as process 1.
- **Interruptions.** Before a touch XCTest looks for an alert only in an app that has announced one. UIKit does that
  with a broadcast, which `target.m` hears and passes on.
- **`resetAuthorizationStatus(for:)`** ends the app. It works for contacts, photos, the microphone, the camera and the
  location.
- **The location** is locationd's, so it is the same in all processes of a run with `-j`. It is cleared when the runner
  exits, as testmanagerd does.
- **The app's end of the socket pair** stays open in the runner until the app answers. macOS shuts down a Unix socket
  whose only reference is a message on its way, as soon as any process closes another Unix socket.
- **Screen recordings** of UI tests are off (`systemAttachmentLifetime`: never). `--attachments <folder>` keeps what the
  tests attach themselves, which each activity brings to `ide.m` when it ends.

`XCTEST_VERBOSE=1 simrun test -v …` prints every request, and XCTest's own debug log.

## Known gaps

- SpringBoard shows what [springboard.md](springboard.md) lists. Without an app under test it doesn't run.
- The only device button is Home.
- `performAccessibilityAudit()`, Siri, pressure and key code events fail with an error that says so.
- Code coverage and performance baselines aren't reported.
- watchOS tests don't run.
- A failed `@MainActor` async test with `continueAfterFailure = false` hangs in XCTest until its timeout, in the
  Simulator too.
