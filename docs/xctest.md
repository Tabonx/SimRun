# Running tests

`skyroom test` runs XCTest, Swift Testing and UI tests without a booted simulator. `skyroom test --help` has the options, the
skill's [test.md](../skills/skyroom/reference/test.md) shows how to use them. `make check CHECK=xctest` runs the bundles in
`tests/xctest`.

- A selection by tags in an `.xctestrun` isn't followed.
- After a crash a new process goes on with the tests after it. When several Swift Testing tests ran at once and the backtrace names
  none of them, they run again, one half and then the other, and so on with each half that crashes. If they hung, they run one by
  one. What ran and the backtrace go to stderr before that. A test with arguments that was between two cases runs again with all of them.
- A selected test that has no result in the end is a failure, whatever the reason.
- With `-j` a suite stays in one process unless it is larger than a process's share.

## How the tests run

XCTest reports only to Xcode, through a session that testmanagerd brokers. `xctest.dylib` (`shims/xctest/`), inserted into the
tests' process, plays both:

| Tests | Process | Loaded by |
|---|---|---|
| hosted by an app | the app | Xcode's `libXCTestBundleInject.dylib` |
| without an app | the platform's `Library/Xcode/Agents/xctest` | itself |
| UI tests | the target's `…-Runner.app` | itself |

Tests of macOS apps run the same way in `xctest-mac.dylib`, built from the same files but for the target's, which is
`src/mac/xctest/target.m`.
Their process is a hidden and confined copy, also of the `xctest` tool ([macos.md](macos.md)).

- The frameworks are the installed Xcode's, found with `DYLD_FRAMEWORK_PATH`.
- `ide.m` is Xcode: it hands XCTest the configuration, asks for the list of tests and says which to run. Results go to `skyroom
  test` as lines of JSON over a FIFO, each before the test goes on.
- XCTest's names of tests have no module. It takes one for a test in the module of the product, and if that is not set, runs nothing of Swift
  Testing by it. So `ide.m` asks for every test in each module that the process has types of, and for all tests as Xcode does, by one identifier.
  What it can't find by name is a test in an extension of a type of the system's or of Objective-C, and one outside of a suite in a module
  without types.
- `daemon.m` is testmanagerd, as an object with NSXPCConnection's methods. Nothing leaves the process.
- The process of a test that fails with `continueAfterFailure = false` ends with status 75, and another goes on.
- An exit test (`#expect(processExitsWith:)`) starts the process again, which inherits the sandbox and the environment, and with it
  `mac.dylib`. XCTest refuses that in any sandbox but the App Sandbox, so `src/mac/xctest/exittest.m` tells it that there is none.
- The protocols are those of Xcode 27.3 (`XCTMessagingChannel_*`). A selector that XCTest no longer has ends the run with an error
  that names it.

## UI tests

The runner launches the app through SkyRoom's socket, with one end of a socket pair as the app's stdin. `target.m` in the app
serves the runner over it.

| Request | Answered by |
|---|---|
| launch, activate, terminate, state | the server, and the app's end of the socket |
| snapshots, attributes, actions | the app's accessibility server, over Mach, as in testmanagerd |
| queries, waiting for idle | XCTAutomationSupport in the app |
| taps, drags, typing | `hid` and `textinput`, at the times the event record says |
| Home, URLs, locations, rotation, appearance, hinge | `system` and `settings` |
| SpringBoard's elements | XCTAutomationSupport in the app's SpringBoard, by way of the app |

- **Accessibility across processes.** A web view's content comes from its own process. Each checks in its accessibility port as a
  per-process service ([simns.md](simns.md#wire-protocol)). The app starts with accessibility on (`SKYROOM_ACCESSIBILITY`), without
  a setting that others share. Tests wait for `-[AXCodeLoader isInitialLoadFinished]`: before, a stepper has no buttons.
- **The client.** UIKit gives XCTest more than others, such as every identifier. AXRuntime tells who asks by the name of the
  process, testmanagerd, so the runner and the app say so themselves (`AXOverrideRequestingClientType(2)`,
  `_AXSetRequestingClient(2)`).
- **Coordinates** are those of the upright screen. SpringBoard converts them for a rotated scene, so `target.m` does.
- **Screenshots** are parts of the portrait display with an orientation. In landscape `app.screenshot()` cuts the app off, because
  XCTest asks for a landscape rectangle.
- **The hinge of an iPhone Duo** takes the nearest `posture` ([fidelity.md](fidelity.md#posture)). XCTest knows one screen, whose
  size is that of the one in use. While the phone is open `springboard` is off, and a test that asks for SpringBoard fails with
  the reason. So does folding behind the Home Screen or an alert of iOS: they don't move to the other screen.
- **SpringBoard** starts when the app or the test first needs it ([springboard.md](springboard.md)). Until then XCTest knows it as
  process 1.
- **Interruptions.** XCTest looks for an alert only in an app that has announced one. UIKit does that with a broadcast, which
  `target.m` passes on.
- **The app's end of the socket pair** stays open in the runner until the app answers. macOS shuts down a Unix socket whose only
  reference is a message on its way, as soon as any process closes another Unix socket.
- The location is the same in all processes of a run with `-j`, and is cleared when the runner exits.
- **Expectations.** XCTest evaluates a predicate once a second, first after a second. `xctest.m` has it look every 0.1 s, but leaves the
  app three times as long to itself as the last look took, up to a second, because the app answers on its main thread. On a clock that jumps
  the looks may be all that a wait costs, so there it also leaves as long as it has waited, but looks at each full second as XCTest does.

### macOS apps

The app answers for itself: XCTAutomationSupport, loaded into it, reads its elements and evaluates the queries through the functions of an
accessibility client, and `mac.dylib` clicks and types as it does for scripts ([macos.md](macos.md)). Nothing asks for a permission, and the
user's pointer, keyboard and menu bar are left alone.

- **Menus.** The hidden app has no menu bar on a display. `target.m` gives its items places where the bar would be, and those of an open menu
  below them: XCTest clicks the bar's item, moves over the others, and asks at each step where they are and which menu is open. A submenu of
  a pop-up button's menu opens in the same way.
- **What isn't hittable** is scrolled to, and if that doesn't help, clicked in its middle, as XCTest does it on a Mac. The click goes to what
  covers it. In a `ScrollView` AppKit finds only the scroll view, so `input.m` looks for the element in SwiftUI's own.
- **Swipes** end where the fingers leave the trackpad: nothing scrolls on by itself.
- **Pictures** have the app's windows on gray, without the menu bar and its menus. They are as large as their pixels, as on any Mac.
- **What the app doesn't get** (`Tell` in `leave.m`), such as a minimized window or a file shown in Finder, or a drop outside of its
  windows, fails the click or the drag that asked for it. A drop that nothing takes is no failure, as with XCTest on any Mac.
- **Web pages** belong to a process that answers only those whom macOS allows to control the Mac. One element without an answer leaves XCTest
  with none, so a web view says that it isn't read and has no elements in it.
- **Another Xcode.** Before the first test `SRCheckXCTest` looks for the methods that the runner and the app call, and whether the messages
  that they answer still take the same arguments. The run ends with an error that names the first that doesn't fit. A message that is new
  fails when XCTest sends it.

`XCTEST_VERBOSE=1 skyroom test -v …` prints every request and XCTest's own debug log.

## Coverage

`--coverage` compares what a build with `-enableCodeCoverage YES` counted with what git says has changed (`coverage.m`).

- **The counters** lie in a file that each process maps (`%c` in `LLVM_PROFILE_FILE`), so those of a test that crashes or is stopped, and of
  an app that its test ends, are there too. Without `%c` a process writes them when it exits, and one that is killed leaves an empty file.
- **The binaries** with `__llvm_covmap` are looked for in everything the test targets name, and `xcrun llvm-cov` joins them with the counters.
- **Changed lines** are those of `git diff --merge-base` and of files that git doesn't have yet, in the repository of the current directory.
  Files that import XCTest or Testing are left out: what doesn't run there is mostly what a failure would do.
- Lines with only a brace or a comment count neither as run nor as missed.

## Not supported

- Device buttons but Home, `performAccessibilityAudit()`, Siri, pressure and key code events, which fail with an error that says
  so.
- In UI tests of macOS apps also scrolling and dragging while a menu is open, pictures of a second display, the keys from F13 up and a second
  app at the same time, which fail in the same way. Items in the right of the menu bar aren't found.
- Performance baselines, screen recordings.
- A failed `@MainActor` async test with `continueAfterFailure = false` hangs until its timeout, in the Simulator too.
