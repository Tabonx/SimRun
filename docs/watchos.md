# watchOS apps

SimRun runs apps built for the watchOS Simulator like iPhone apps, on a watchOS runtime, without Carousel, the watch's
SpringBoard. An app is told apart by its executable: `LC_BUILD_VERSION` platform 9 (`WATCHOSSIMULATOR`). The first one starts a
second simns from the watchOS runtime, which is then paired with the iPhone ([pairing.md](pairing.md)).

## SimRun's libraries

dyld_sim skips an inserted library of another platform without a word. So simns, `xpcservices.dylib`, `app.dylib` and
SimFramebuffer exist twice, in `lib/` and `lib/watchos/`. The watchOS ones are the same builds with `LC_BUILD_VERSION` changed
(`vtool -set-build-version`), because the watchOS SDK has no IOSurface headers and marks `mach_msg`, `posix_spawn` and UIKit
unavailable. The runtime has them all. `SRIsWatch()` tells which platform a process is.

## Launch

A SwiftUI watch app's `main` calls WatchKit's `WKApplicationExtensionMain`, then `WKApplicationMain` and `UIApplicationMain` with
`SPApplication`. The scenes module hosts it with Carousel's values, and the watch module answers for LaunchServices:

| What | Without it | SimRun |
|---|---|---|
| `+[LSBundleRecord bundleRecordForCurrentProcess]` | aborts: "Unexpected app type 0", "Unable to start application" | a fake `LSApplicationRecord` subclass with `watchKitApplicationType` 1, URL, bundle ID and name. Every other getter is nil or 0, as a half-made record traps |
| `WKApplicationExtensionMain` | aborts without the record's type | interposed to call `WKApplicationMain` |
| the scene's specification | `PUICApplicationEnvironment` throws, as UIKit's settings lack `-keepsContextsInBackground` | `CUISWKApplicationSceneSpecification` and `PUICApplicationSceneTransitionContext` |
| the scene's identifier | the app connects with no window | the bundle identifier. Only for that one `SPApplicationDelegate` gives the scene its delegate |
| safe area, margins | the iPhone's | CarouselUIServices' `CSLUIKitSceneMetricsConfigureSceneSettingsForCurrentDisplay` |

## The Digital Crown

Scrolling turns the Crown instead of dragging a finger. It is a scroll IOHIDEvent to the key window whose integer ScrollY
PepperUICore reads as 1/200 of a revolution (`-[UIEvent _puic_crownHIDEvent]`). SimRun sends one unit per 1.5 points. watchOS
decides how far that scrolls, so the distance isn't exact.

## Not supported

- Text input: watchOS types in Quickboard, a view service that SimRun doesn't host.
- The status bar's clock (`com.apple.UIKit.statusbarserver`), the side button, Always On, complications, notifications.
- Builds for Apple Watch devices.
