# Looking like the Simulator

A SimRun screenshot is the Simulator's (`simctl io screenshot`), pixel for pixel, and what a developer switches in the
Simulator can be switched here, while the app runs. This is about how, and how it is checked.

## Settings

`simrun set <app> <key>=<value>…` switches them in a running app, `simrun run --set <key>=<value>` starts it with them,
and a script calls `app.set({ … })` ([scripting.md](scripting.md)). They are the app's alone and nothing is stored: the
next launch starts with the defaults. `=default` undoes one. A wrong key or value changes nothing and prints what there is.

| Key | Values |
|---|---|
| `appearance` | `light`, `dark` |
| `text-size` | `extra-small` … `extra-extra-extra-large`, `accessibility-medium` … (simctl's names), or `accessibility1`–`accessibility5` |
| `increase-contrast`, `reduce-motion`, `reduce-transparency`, `bold-text`, `button-shapes`, `on-off-labels`, `differentiate-without-color` | `on`, `off` |
| `voiceover` | `on`, `off`: what the app is told. Nothing speaks and touches stay as they are |
| `orientation` | how the device is held: `portrait`, `portrait-upside-down`, `landscape-left`, `landscape-right` |
| `keyboard` | `hardware`: the Mac's keyboard types (default); `software`: the on-screen keyboard comes up |
| `locale` | the app's language and region: `cs`, `ar_EG`, `pt-BR` |
| `layout-direction` | `ltr`, `rtl` |
| `time-zone` | the zone the app is in: `Europe/Prague`, `UTC` |
| `springboard` | `on`, `off` (default): iOS's own permission alerts, banners, Home Screen and Lock Screen ([springboard.md](springboard.md)) |
| `status-bar` | `on`, `off`: leaves the status bar out |
| `time` | `H:MM`, 24 hours; shown as the region writes it |
| `data-network`, `wifi-mode`, `wifi-bars`, `cellular-mode`, `cellular-bars`, `operator-name`, `battery-state`, `battery-level` | those of `simctl status_bar override` |

- Appearance, contrast and orientation are scene settings. Text size is UIKit's own override of the system preference. The
  other switches are libAccessibility's per-process overrides, which Xcode's Environment Overrides use. They are on before
  the app runs: a change during its launch can lay it out differently.
- `locale` and `layout-direction` are read once by an app, so they start it again, as iOS does when the language changes.
  The process, its window and its log stay (`execve`), its state doesn't. `simrun set` returns when the new UI has settled.
  Both go into `NSArgumentDomain`, where Xcode's App Language option puts them.
- `time-zone` changes while the app runs, as on a trip: `NSSystemTimeZoneDidChange`, then
  `applicationSignificantTimeChange` and its notification, all on the main thread. The Simulator's app gets the same after
  the Darwin notifications a device posts. Scheduled notifications follow it ([system.md](system.md#notifications)). The
  date stays what `--date` and `--clock` make it. `default` is the launch's `--time-zone`, or the Mac's. A web page that is
  already open keeps the old zone.
- Watch apps have no settings.

## The status bar

SpringBoard draws it over every app with SystemStatusUI's `STUIStatusBar`. The statusbar module puts the same view in a
CAContext of its own, which the render module shows above the scene. The app can't find it: it is in none of its
windows. Style and visibility come from the scene's client settings, as in SpringBoard. The app is told the height of this
view. UIKit's own answer in an app is that of the older `_UIStatusBar`, 24 instead of 32 pt on an iPad.

- By default it shows what a booted Simulator does: the time, Wi-Fi, a full battery, no cellular service.
- Its language and direction are the device's: `-AppleLanguages` among an app's arguments doesn't change them, `locale` does.
- The overrides mean what they do for simctl. A battery level alone is a charged battery. Any cellular setting but the
  operator's name turns the service on.
- With a fixed `time` in Arabic, simctl writes Latin digits. SimRun writes Arabic ones, as the clock does without one.
- The Dynamic Island and the home indicator aren't drawn, because they aren't in the Simulator's screenshots either (the
  indicator fades out).

## The on-screen keyboard

UIKit draws the keyboard in the app's process, by default into a scene that SpringBoard's keyboard arbiter hands out. The
keyboard module turns that off (UIKit's feature flags `keyboard_frontboard_scenes` and `kbarbiter_in_inputui`). UIKit then
uses a window of its own, whose CAContext the render module shows above the scene.

- The window would turn its layer from the portrait display to the interface. The module keeps it from that
  (`_windowOwnsInterfaceOrientationTransform`), so its coordinates are the scene's, like every other window's.
- The runtime's kbd decides the capital at the start of a sentence, the corrections and the suggestions. The app asks it
  itself once `inputui_candidate_generation_flow` is off. With the flag on, the InputUI process would.
- Tapping the dictation key does nothing, as in the Simulator. Without a network the key is dimmed.
- In landscape UIKit's fallback puts the keys a point or two off. The module gives it the app's safe area and the padding
  UIKit looks up per device.
- Scripts tap the keys: `app.getByRole("key", { name: "q", exact: true })`.
- `KEYBOARD_DISABLE=1` launches an app without the module.

## Orientation

The display stays portrait, as a device's does. The render module turns the scene on it, and simfb turns each frame back
while it copies it, so the window, screenshots and input see an upright picture in the scene's points.

- `orientation` is the device's. The interface follows if the app supports it, by SpringBoard's resolver
  (`BSCanonicalOrientationMapResolver`) and the view controllers' `supportedInterfaceOrientations`, or Info.plist until
  they have said. An iPhone app without upside down stays upright.
- When the app stays as it was, the inspector says so under the row Orientation, and `simrun set` prints it: "this app
  stays in portrait: it doesn't support the orientation". Both go by the interface, not by Info.plist, and give the app
  a second to turn. Nothing is said once the app has asked for an orientation of its own, until the
  device is turned again.
- `requestGeometryUpdate(.iOS(interfaceOrientations:))` turns it too, until the device is turned again.

## The device's metrics

Safe areas, corner radius and where bars go are in SpringBoard's code. Guesses put the floating tab bar 13 pt too high.
`simshell` loads the runtime's own SpringBoard, asks it, and writes the answers, UIKit's own resolver objects, to
`~/Library/Caches/dev.simrun.SimRun/DeviceMetrics` (`SIMRUN_METRICS`). Every SimRun on the Mac reads them there. The scenes
module runs it once per runtime and device, and the first launch on a device waits for it
([launch.md](launch.md#the-very-first-launch)).

If it fails, the log says so and the metrics are UIKit's defaults. It writes nothing once the app has quit: without the
app's display SpringBoard answers for a small phone.

iOS 27 also tells an app what of the screen is covered: the status bar and the Dynamic Island or the notch. UIKit keeps
popovers out of there. `shell.m` works these regions out from the metrics. An iPhone Duo gets none yet.

SpringBoard's selectors change between releases: two of those in iOS 27.1 are gone in iOS 27.3. The `metrics` check fails when
a question goes unanswered.

## Comparing

```sh
make core test-apps test-programs
tests/fidelity/compare.sh -d "iPhone 17e" -s appearance=dark build/apps/SUI.app   # one screen
tests/fidelity/all.sh                                                             # apps × devices × settings, 20 minutes
tests/fidelity/settings.sh                                                        # what simrun set switches and refuses
```

`compare.sh` runs an app in both with the same settings, waits until each stands still and lists the rectangles that
differ. It makes a Simulator of its own and touches no other. `simrun.png`, `simulator.png` and `diff.png` are in
`build/fidelity/`.

- An animation that never ends can't be compared (Glass). Leave a rectangle that differs by itself out with `-i`.
- The Simulator leaves a few dark pixels in a corner of the picture. They don't count.
- iPhone Duo can't be turned from outside in the Simulator. Turn it from inside the app.

## Not the same

- An iPhone app on an iPad fills the screen. The Simulator shows it in a frame.
- An iPad app is always full screen, without the window controls of Windowed Apps.
- The device's motion doesn't turn it ([motion.md](motion.md)).
