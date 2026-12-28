# Architecture

SimRun runs unmodified iOS Simulator builds as plain macOS processes, with the Simulator's own UIKit, SwiftUI and QuartzCore.
There is no `launchd_sim`, `backboardd` or Simulator.app. What they do for an app is reimplemented, mostly inside the app. watchOS
Simulator apps run the same way, without Carousel ([watchos.md](watchos.md)).

It needs Apple silicon, Xcode with an iOS Simulator runtime, and apps that use the UIScene life cycle.

## Processes

```
simrun ───── unix socket ──▶ the server (SimRun --serve)      hosts all apps: a window each, input, the sim2host services
the interface (SimRun.app) ─▶   │                             (IOSurface, Metal, pasteboard, file panels, privacy, motion, camera)
                                ├─ simns --serve              stands in for launchd_sim, one per runtime in use
                                │    └─ trustd, cfprefsd, …   the runtime's daemons, started on demand, shared by all apps
                                └─ app                        its bootstrap port is a simns namespace of its own; inserted:
                                     xpcservices.dylib        starts the frameworks' bundled XPC services
                                     app.dylib                a module per folder of shims/app, their order is in app.h
                                     determinism.dylib        only with a clock, a date or a seed
                                     SimFramebuffer           the render server's display, sends frames to the window
```

- **The interface** is what a person opens: the menu bar item, the window with all runs, the settings. It hosts no app and knows
  runs only through the servers' sockets and what is on disk. Quitting it ends nothing.
- **The server** hosts the apps. `simrun` and the interface start it when they need one, and it exits after an idle hour. It is a
  bundle of its own (`Contents/Helpers/SimRun.app`), because with one bundle ID for both, opening SimRun reached the server.
- **`simrun`** sends one request per connection (`include/simrund_proto.h`), with the terminal's arguments, environment and stdio.
- The server is spawned responsible for itself, so macOS asks for the microphone for SimRun and not for the terminal.

`make` builds SimRun Dev (`dev.simrun.dev`), `make RELEASE=1` and `tools/publish` build SimRun (`dev.simrun.SimRun`). Each has its
own settings, macOS permissions, socket and data (`~/Library/Developer/SimRun` or `SimRunDev`) and logs (`~/Library/Logs/…`). They
share device metrics, LaunchServices' databases and shaders in `~/Library/Caches/dev.simrun.SimRun`, which are expensive and made
by the runtime.

A `simrun` replaces an idle server of another version on its own kind's socket. Otherwise it hands over to the `simrun` of the
server that is there (`KindOfSocket` in `src/host/simrun/client.m`). The login item is a LaunchAgent, because `SMAppService` keeps
the path of the version that registered it.

## A launch

1. `simrun run` sends the request. The server picks the runtime, the device type and the data container (`server/launch.m`). A
   profile has one run of an app at a time. Only a launch that a command waits for may be a second one.
2. A build for devices is copied and converted first (`apps/devicebuild.m`): an APFS clone, thinned to arm64, marked
   `IOSSIMULATOR`, a `__RESTRICT` segment renamed because dyld would ignore inserted libraries, signed ad hoc. The same goes for a
   simulator build that is signed with a certificate but lacks `_CodeSignature`, as Xcode leaves the runner of UI tests: macOS
   never lets such a process start.
3. simns makes a namespace for the app. The app is forked from a template that dyld has already loaded ([launch.md](launch.md)),
   or spawned.
4. In the app, `app.dylib` starts the render server ([render.md](render.md)) and gives UIKit its scene ([scenes.md](scenes.md)).
5. Frames go to the window as IOSurfaces. Mouse and keys come back as HID events ([hid.md](hid.md)), text through an input method
   ([textinput.md](textinput.md)).

An app never outlives SimRun, nor a `simrun run` that waits for it. If simns dies, its apps end and the next launch starts
another.

## Runs

- **How it was launched** never changes. `relaunch` repeats the request with what is at the app's path now.
- **Whose it is:** a person's if the interface or a terminal started it, else an agent's (`SRIsPerson`).
- **Its window** can be closed and opened again without ending the app. An agent's opens behind the others.
- **Who controls it:** a person only looks at an agent's run until they choose Take Over. Commands work either way.
- **Who uses it:** commands, scripts, clicks and keys count. An open window and pictures only put off the clean-up.
- The last 50 runs, and the last 50 of a person's, stay in `runs/` beside the server's log for other processes
  (`server/record.m`).
- Whatever replaces or deletes data asks one question first, which names what goes and the runs that end (`run/question.m`). Only
  that may go.

A headless run has no window and pasteboards of its own, its file pickers wait for `simrun pick`, and at most 20 frames a second
are drawn.

The window with all runs finds every SimRun on the Mac by its socket (`src/host/running`), also those of `tools/sandbox`, and the
booted simulators. Whether a simulator is in use is an estimate from its boot time, app launches and processes. None counts as
unused while Simulator or Device Hub is open. Quitting Device Hub shuts down every booted simulator.

## Runtimes and devices

- Runtimes come from `simctl list runtimes`. A runtime root is spelled by its real path: by `/var/run/…` CoreText doesn't load the
  Chinese and Japanese fonts of a cryptex, and LaunchServices' database is only for processes with its root.
- SimRun's own runtime is chosen in the Settings and read once at the server's start. An app on another one gets a second simns
  with that runtime's daemons.
- All runtimes share the data directory, so apps on two of them have two cfprefsd over the same files.
- A device is a CoreSimulator device type. Its `capabilities.plist` (`SIMULATOR_CAPABILITIES`) is what MobileGestalt answers from.
  Without it there is no Dynamic Island, among others. Safe areas and bars are SpringBoard's for the device
  ([fidelity.md](fidelity.md#the-devices-metrics)).
- An iPhone and an Apple Watch are paired once a watch app runs ([pairing.md](pairing.md)).

## Data containers

- An app's `HOME` is `data/Containers/Data/Application/<bundle id>`. Containers are a convention, only `--sandbox` confines an
  app.
- A profile is another container, `data/Containers/Data/Profiles/<bundle id>/<name>`. Its app groups and keychain are in its
  `Library/SimRun/Shared`, which `SIMRUN_SHARED` names. The default profiles of all apps share theirs, as on a device.
- The permission for the location is the same in all profiles, because it is locationd's.
- cfprefsd remembers the preferences of a deleted container by its path. So it is restarted when an app is about to run in a
  profile with a deleted one's name.

## Where things are

Checks are run with `make check CHECK="…"` ([checks.md](checks.md)). `CHANGED=1` picks them for you.

| Folder | Purpose | Checks | Doc |
|---|---|---|---|
| `include/` | the protocols between the processes | all | the headers |
| `src/host/simrun/` | the command line | cli | [reference.md](reference.md) |
| `src/host/simrun/build/`, `reload/` | `simrun build`, `simrun reload` | build reload | [build.md](build.md), [hot-reload.md](hot-reload.md) |
| `src/host/simrun/capture/` | `simrun capture` | capture | [capture.md](capture.md) |
| `src/host/simrun/test/`, `src/sim/shims/xctest/` | `simrun test` | xctest | [xctest.md](xctest.md) |
| `src/host/running/` | finding every SimRun and simulator | everything hub | above |
| `src/host/simbox/`, `simrund/isolation/` | `--sandbox` | isolation | [reference.md](reference.md#sandbox) |
| `src/host/simrund/server/` | requests, launches, profiles, records | runs launch profiles stress | above |
| `src/host/simrund/session/` | an app's window, frames, input, templates | window launch | [launch.md](launch.md) |
| `src/host/simrund/apps/`, `device/` | builds, device builds, runtimes, devices, pairing | apps first-launch | above |
| `src/host/simrund/interface/`, `hub/`, `run/` | menu bar, settings, all runs, app pages, the Run sheet | hub app-page menu-bar runs | above |
| `src/host/simrund/inspector/` | the inspector's tabs | conditions layers | [inspect.md](inspect.md) |
| `src/host/simrund/crash/` | why an app died | crash | [reference.md](reference.md#crashes) |
| `src/host/simrund/sim2host/` | the Mac's GPU, pasteboard, panels, sensors, cameras for apps | pasteboard camera motion documents | the module's |
| `src/sim/simns/` | the stand-in for launchd_sim | daemons containers | [simns.md](simns.md) |
| `src/sim/simfb/`, `shims/app/render/`, `shims/xpcservices/` | display, render server, shader compiler | still unwatched | [render.md](render.md) |
| `src/sim/simshell/` | asks SpringBoard for a device's metrics | metrics | [fidelity.md](fidelity.md#the-devices-metrics) |
| `src/sim/simstore/`, `shims/storekitd/` | test purchases | system | [system.md](system.md#purchases) |
| `src/sim/simpair/`, `shims/wcd/` | the paired watch | watchconnectivity | [pairing.md](pairing.md) |
| `src/sim/shims/template/` | launch templates | launch conformances | [launch.md](launch.md) |
| `src/sim/shims/determinism/`, `app/http/` | clock, seeds, recorded network | determinism network | [determinism.md](determinism.md) |
| `src/sim/shims/widgets/`, `app/springboard/`, `runningboardd/`, `lsd/` | widgets and the runtime's SpringBoard | springboard home widgets | [springboard.md](springboard.md) |
| `src/sim/shims/locationd/`, `tccd/`, `sharingd/`, `app/system/` | what iOS does to an app | system share | [system.md](system.md) |
| `src/sim/shims/containermanagerd/`, `cfprefsd/` | app groups, preferences | containers | [simns.md](simns.md) |
| `src/sim/shims/app/scenes/`, `watch/` | the app's scene | hello | [scenes.md](scenes.md), [watchos.md](watchos.md) |
| `src/sim/shims/app/hid/`, `textinput/` | touches, keys, text | input keyboard | [hid.md](hid.md), [textinput.md](textinput.md) |
| `src/sim/shims/app/settings/`, `statusbar/`, `keyboard/` | `simrun set`, status bar, on-screen keyboard | animations keyboard | [fidelity.md](fidelity.md) |
| `src/sim/shims/app/script/` | `simrun eval` | showcase swiftui overlays | [scripting.md](scripting.md) |
| `src/sim/shims/app/reload/`, `swift/` | code into a running app, conformances | reload conformances | [hot-reload.md](hot-reload.md) |
| `src/sim/shims/app/webkit/`, `webinspectord/` | web views | webview | [webkit.md](webkit.md) |
| `src/sim/shims/app/mps/` | MPSGraph | mps | [mps.md](mps.md) |
| `src/sim/shims/app/pboard/`, `drag/`, `docpicker/` | pasteboard, drags, file pickers | pasteboard documents overlays | [pasteboard.md](pasteboard.md), [dragdrop.md](dragdrop.md), [docpicker.md](docpicker.md) |
| `src/sim/shims/app/audio/`, `tcc/`, `camera/`, `motion/` | sound, permissions, sensors | mute camera motion | [microphone.md](microphone.md), [camera.md](camera.md), [motion.md](motion.md) |
| `src/sim/shims/app/keychain/` | the fake keychain | keychain | [keychain.md](keychain.md) |
| `tests/`, `tools/` | checks and test apps; `sandbox`, `publish`, `crash.py` | | [checks.md](checks.md) |

Every inserted library is loaded in more processes than the app. Interposers are live wherever it is loaded, so each asks
`SRModuleOn` first. Rebuilding while SimRun is open is safe, but the old server shows no file panels until it is restarted
([docpicker.md](docpicker.md#macos)).
