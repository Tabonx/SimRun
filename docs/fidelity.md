# Looking like the Simulator

A SkyRoom screenshot is the Simulator's, pixel for pixel, and `skyroom set` switches what the Simulator's menus and `simctl ui` do.
A wrong key lists all of them.

## Settings

- They are the app's alone and nothing is stored. The next launch starts with the defaults.
- Appearance, contrast and orientation are scene settings. Text size is UIKit's own override. The other switches are
  libAccessibility's per-process overrides, as Xcode's Environment Overrides use. They are on before the app runs, because a
  change during its launch can lay it out differently.
- `locale` and `layout-direction` are read once by an app, so they start it again with `execve`: the process, its window and its
  log stay, its state doesn't. Both go into `NSArgumentDomain`.
- `time-zone` posts `NSSystemTimeZoneDidChange`, then `applicationSignificantTimeChange` and its notification, all on the main
  thread. A web page that is open keeps the old zone.
- `voiceover=on` only tells the app. Nothing speaks and touches stay as they are.

### The speed of animations

`animations` changes only how long animations take. `Date`, timers and the network keep the real time, unlike with
[`--clock`](determinism.md#the-clock).

The durations of UIKit's and SwiftUI's animations are multiplied by `UIAnimationDragCoefficient()`, which is 10 while the
Simulator's Slow Animations is on. `_SetUIAnimationDragCoefficient` sets another, but only with the feature flag
`UIKit/UIPreferences`, which the settings module answers for (`features.m`).

| | `0.1` | `instant` |
|---|---|---|
| `UIView.animate`, `withAnimation`, springs, keyframes, symbol effects | 10 times longer | 10 to 150 ms |
| push, pop, alert, menu, popover, switch, scrolling by code, Liquid Glass | 10 times longer | 3 to 15 times shorter |
| sheet, full screen cover | 10 times longer | **as usual**: UIKit computes them frame by frame |
| the on-screen keyboard | 10 times longer | comes as usual, goes at once |
| the app's own `CAAnimation`, `TimelineView`, what a finger moves | as usual | as usual |

- `instant` is 20 times faster. Any faster, SwiftUI's animations take their usual time again.
- `UIView.setAnimationsEnabled(false)` would make sheets instant too, but a pulse that starts again from its completion handler
  would never let the main thread rest.

## The status bar

SpringBoard draws it with SystemStatusUI's `STUIStatusBar`. The statusbar module puts the same view in a CAContext of its own
above the scene, where the app can't find it. Style and visibility come from the scene's client settings. The app is told this
view's height: UIKit's own answer is that of the older `_UIStatusBar`, 24 instead of 32 pt on an iPad.

- By default it shows what a booted Simulator does. The overrides mean what they do for simctl: a battery level alone is a charged
  battery, any cellular setting but the operator's name turns the service on.
- With a fixed `time` in Arabic, simctl writes Latin digits, SkyRoom Arabic ones.
- The Dynamic Island and the home indicator aren't drawn, because they aren't in the Simulator's screenshots either.

## The on-screen keyboard

UIKit draws it in the app, by default into a scene that SpringBoard's arbiter hands out. The keyboard module turns that off
(feature flags `keyboard_frontboard_scenes` and `kbarbiter_in_inputui`). UIKit then uses a window of its own, which the render
module shows above the scene.

- The window would turn its layer from the portrait display to the interface. The module keeps it from that
  (`_windowOwnsInterfaceOrientationTransform`).
- The runtime's kbd corrects and suggests. With `inputui_candidate_generation_flow` off the app asks it itself. All profiles share
  it, so it learns no words.
- Two apps that begin to type at the same time get no corrections, on iOS 26.5 and 27.2. Why isn't known.
- UIKit drops the keys of the first 0.3 s of a new keyboard, as if after a tap with two fingers. The module has it take them
  (`lastTwoFingerTapTimestamp`).
- Whether a hardware keyboard keeps it away is a preference that all apps share, and off until a keyboard is attached. Each app
  has its own, on from the start. As after the first hardware key in the Simulator, a second tap into the field leaves it away.
- In landscape UIKit's fallback puts the keys a point or two off. The module gives it the app's safe area and the padding UIKit
  looks up per device.

## Orientation

The display stays portrait, as a device's does. The render module turns the scene on it, and simfb turns each frame back as it
copies it.

- `orientation` is the device's. The interface follows by SpringBoard's resolver (`BSCanonicalOrientationMapResolver`) and
  `supportedInterfaceOrientations`, or Info.plist until the view controllers have said. An iPhone app without upside down stays
  upright.
- `set` reports "this app stays in portrait" by the interface, not by Info.plist, and gives the app a second to turn.
- `requestGeometryUpdate` turns it too, until the device is turned again.

## Posture

An iPhone Duo has two displays from the start, the cover and the inner one, and `posture` moves the scene from one to the other.
`UIScreen.mainScreen` stays the cover, so code that needs the screen in use asks `SRScenesScreen()`.

- The app gets three scene updates, in SpringBoard's order: where the bars go on the other screen, then the move there, then that
  the fold divides the screen. SpringBoard sends the last one about 200 ms later, here it follows at once. An app can tell them
  apart: a popover adapts in the first one and is laid out in the second.
- The angle jumps. In the Simulator it runs through the degrees between. There the hinge of a closing phone is `closed` before the
  move too, but reaches 0° after it.
- On closing, the Simulator mostly changes the horizontal size class just before the move, at times with it, as here. Sent before,
  popovers didn't adapt and `willTransition(to:with:)` was left out, which it isn't there.
- An app that opens gets one more `willTransition(to:with:)` in the Simulator, whose size classes are the same.
- `partially-open` is 130°, what Device Hub's Partially Open sets. In the Simulator an app reads 133.8° then.
- SpringBoard doesn't run on the inner display, where its `FBSDisplayConfiguration` asserts. So its screens need a closed phone.
- After the phone is closed with the keyboard up, the keyboard is 3 points lower until it is shown again.

## The device's metrics

Safe areas, corner radius and where bars go are in SpringBoard's code. Guesses put the floating tab bar 13 pt too high. `simshell`
loads the runtime's SpringBoard, asks it, and keeps the answers, UIKit's own resolver objects, in
`~/Library/Caches/com.tabonx.skyroom/DeviceMetrics`, once per runtime and device. The first launch on a device waits for it.

- If it fails, the log says so and the metrics are UIKit's defaults. Without the app's display SpringBoard answers for a small
  phone, so nothing is written once the app has quit.
- iOS 27 also tells an app which regions the status bar and the island cover. `shell.m` works them out, on an iPhone Duo
  SpringBoard does.
- SpringBoard's selectors change between releases. The `metrics` check fails when a question goes unanswered.

## Comparing

```sh
make core test-apps build/tests/turn
tests/fidelity/compare.sh -d "iPhone 17e" -s appearance=dark build/apps/SUI.app   # one screen
tests/fidelity/all.sh                                                             # apps × devices × settings, 20 minutes
```

It makes a Simulator of its own. The pictures are in `build/fidelity/`. Leave a rectangle that differs by itself out with `-i`. An
endless animation can't be compared. In the Simulator an iPhone Duo is turned and folded by a UI test, with
`XCUIDevice.shared.orientation` and `XCUIDevice.shared.hinge`.

## Not the same

- An iPhone app on an iPad fills the screen. The Simulator shows it in a frame.
- An iPad app is always full screen, without window controls.
- The device's motion doesn't turn it ([motion.md](motion.md)).
- An iPhone Duo folds without the animation, and has no StandBy and no two apps side by side.
