# SimRun docs

Start here:

- [architecture.md](architecture.md) — how SimRun runs a Simulator app without the Simulator: the server, the
  launchd_sim stand-in, the injected libraries, data containers, source layout and building
- [crashes.md](crashes.md) — why an app crashed: `simrun run` says, `simrun crash` tells later
- [isolation.md](isolation.md) — `--sandbox`: an app kept out of the Mac's files
- [checks.md](checks.md) — `make check`: the regression checks, and how to add one
- [reference.md](reference.md) — scripts, environment variables, keyboard shortcuts and known gaps
- [cli.md](cli.md) — `simrun` for coding agents: detached launches, exit statuses, `--json`, the MCP server
- [hub.md](hub.md) — the overview by checkout, the pages of apps, unused and ended runs, and booted simulators

Write-ups of each part:

- [simns.md](simns.md) — how sim libxpc finds launchd, the XPC-pipe routines, service inventory, on-demand daemons (and
  how they come back when they die)
- [launch.md](launch.md) — launch templates: apps as forks of a process dyld has already loaded, when one may be used,
  priorities, launch times and how to measure them
- [render.md](render.md) — in-process render server, the SimFramebuffer API, sim2host GPU/IOSurface services
- [scenes.md](scenes.md) — how UIKit obtains a UIWindowScene and the in-process FrontBoard host
- [fidelity.md](fidelity.md) — looking like the Simulator: settings switched while an app runs, the status bar, orientation,
  the device's metrics from SpringBoard, comparing screenshots
- [system.md](system.md) — what iOS does to an app: URLs, background and suspension, notifications and pushes,
  permissions, location, widgets, web sign-in; which daemons run and which are stood in for
- [springboard.md](springboard.md) — `springboard=on`: the runtime's own SpringBoard around an app: permission
  alerts, banners, the Home Screen with widgets, Live Activities, the Lock Screen
- [hid.md](hid.md) — input injection, keyboard focus/deferring, event fields
- [textinput.md](textinput.md) — the app's input method: text into the focused text input through UITextInput, as
  the keyboard puts it there; in order with keys; the window's Mac input methods (marked text, candidate window)
- [pasteboard.md](pasteboard.md) — UIPasteboard ⇄ Mac pasteboard: the pasted protocol, UIKit's cache, the fake server
- [dragdrop.md](dragdrop.md) — drag & drop within an app: the druid protocols, drag HID events, the in-process drag
  server
- [docpicker.md](docpicker.md) — document pickers with the Mac's open and save panels, and the document browser
- [microphone.md](microphone.md) — recording: the Mac's microphone, what the Mac plays or an audio file as the app's
  microphone, and its permission
- [camera.md](camera.md) — camera capture: the Mac's camera, an image or a video file behind `AVCaptureSession`,
  Vision barcode/face detection, `UIImagePickerController(.camera)` and camera TCC
- [motion.md](motion.md) — CoreMotion from a MacBook's accelerometer, gyroscope and lid angle: the SPU's HID
  sensors, turning them on, CoreMotion's samples, device motion fused in the app, the screen as the phone
- [keychain.md](keychain.md) — the fake keychain: SecItem semantics, the plaintext store, access groups, the items
  in the inspector
- [watchos.md](watchos.md) — watchOS apps: their runtime and device, SimRun's libraries marked for the watchOS
  Simulator, WatchKit's launch without Carousel or LaunchServices, the Digital Crown
- [pairing.md](pairing.md) — the paired iPhone and Apple Watch: two devices, joining their IDS relays and pairing
  through NanoRegistry as CoreSimulator does, WatchConnectivity without LaunchServices, an iPhone app's Watch app
- [webkit.md](webkit.md) — WKWebView: BrowserEngineKit process launches, the extension entry point, the Launch
  Services wait
- [mps.md](mps.md) — MPSGraph on the simulator's GPU: the device descriptor's missing architecture, private heaps
- [scripting.md](scripting.md) — `simrun eval`: JavaScript in a running app, its accessibility tree, input from
  scripts
- [hot-reload.md](hot-reload.md): `simrun reload`, changed Swift code in the running app: what can change, how the files
  are compiled and linked into the process, `run --reload`
- [capture.md](capture.md) — `simrun capture`: pictures of many states, devices and settings at once, compared with earlier ones
- [build.md](build.md): `simrun build`, Xcode's build service asked directly, without the seconds `xcodebuild` takes
- [determinism.md](determinism.md) — runs that repeat: the app's own clock, seeds, HTTP recorded, replayed and answered
  by scripts, saved states of its data
- [xctest.md](xctest.md) — `simrun test`: XCTest, Swift Testing and UI tests without a booted simulator, standing in for
  Xcode and testmanagerd in the tests' process
- [remote.md](remote.md) — the runs on a phone: crashes, logs and apps live over WebRTC (Google's prebuilt WebRTC,
  H.264 levels, who can reach what, the data channel's messages, the soft keyboard)
- [inspect.md](inspect.md) — the layer tree, live: Core Animation's commit hook, change batches, the Mac copy drawn by
  real CALayers, and the 3D view (the inspector's tab Layers, `simrun inspect`)
- [research-log.md](research-log.md) — chronological findings from the investigation (paths in it refer to the
  original prototype layout)
