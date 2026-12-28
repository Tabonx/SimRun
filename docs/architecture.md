# Architecture

SimRun runs unmodified **iOS-Simulator** app builds as plain macOS processes: the Simulator's own UIKit, SwiftUI and
QuartzCore, without `launchd_sim`, `backboardd`, SpringBoard or Simulator.app. **watchOS-Simulator** apps run the same
way, without Carousel ([watchos.md](watchos.md)). The system services those normally
provide are reimplemented (mostly in-process), and the app appears in an ordinary Mac window with mouse/keyboard input.

## How it works

```
simrun (CLI) ───unix socket──▶ build/bin/simrund   macOS AppKit server: one window per app, input forwarding, and the
  argv, env, stdio fds                   │            host-side "sim2host" services (com.apple.IOSurface.Remote via
                                         │            IOSurfaceRemoteServer, com.apple.metal.simulator via MTLSimImplementation,
                                         │            dev.simrun.pasteboard: the Mac's NSPasteboard, dev.simrun.docpicker:
                                         │            the Mac's open and save panels; dev.simrun.privacy: SimRun's
                                         │            microphone permissions; dev.simrun.motion: the Mac's
                                         │            accelerometer, gyroscope and lid; com.apple.audio.audiohald:
                                         │            the Mac's coreaudiod, looked up and passed on;
                                         │            com.apple.SystemConfiguration.configd: its network, likewise)
                                         ├─ build/bin/simns --serve   launchd_sim stand-in speaking sim libxpc's XPC-pipe protocol;
                                         │     │                      one private namespace per app layered over a shared global one;
                                         │     └─ trustd, cfprefsd…   real sim daemons launched on demand, shared by all apps
                                         └─ each app (bootstrap port = its namespace), with DYLD_INSERT_LIBRARIES =
                                              xpcservices.dylib  the frameworks' bundled XPC services (Metal's shader
                                                             compiler, MTLCompilerService; MapKit's SnapshotService) spawned
                                                             for the app as launchd_sim would; all of SimRun such a service gets
                                              app.dylib      one module per folder of shims/app, started in this order by
                                                             app/app.m, each in the processes it belongs in (the app;
                                                             for container, tcc, audio also WebKit's extensions):
                                                locale       the Mac's language & region (locale, languages, 24-hour
                                                             time, first weekday...) into the device's global preferences
                                                settings     appearance, text size, orientation, language... of this
                                                             app, switched while it runs (fidelity.md)
                                                container    the app's HOME as its sandbox container
                                                             (sandbox_container_path_for_pid)
                                                watch        watchOS apps: WatchKit's launch without LaunchServices
                                                             (watchos.md)
                                                render       starts the in-process CA render server (CAWindowServer) and
                                                             hosts the scene's layers on the display (SpringBoard's job)
                                                scenes       in-process FrontBoard host (creates/updates the UIWindowScene)
                                                statusbar    SpringBoard's status bar above the scene (fidelity.md)
                                                keyboard     UIKit's on-screen keyboard above the scene (fidelity.md)
                                                hid          mouse/keyboard -> IOHIDEvents -> -[UIApplication _enqueueHIDEvent:];
                                                             trackpad scroll/pinch/rotate as real touches (hid.md)
                                                textinput    the input method: text into the focused UITextInput, as
                                                             the keyboard puts it there (textinput.md)
                                                pboard       in-process pasteboard daemon (com.apple.pasteboard.pasted)
                                                             backed by the Mac pasteboard via simrund (pasteboard.md)
                                                drag         in-process drag server (druid) for drag & drop within the app
                                                             (dragdrop.md)
                                                docpicker    UIDocumentPickerViewController picks with the Mac's open and
                                                             save panels (docpicker.md)
                                                accessibility  accessibility on from the start, for UI tests
                                                             (xctest.md)
                                                keychain     fake keychain: the SecItem API over a plaintext plist in the
                                                             data directory (keychain.md)
                                                network      HTTP requests recorded, replayed, or answered by scripts;
                                                             nothing else gets out while offline (determinism.md)
                                                webkit       launches WKWebView's helper processes (WebContent, Networking,
                                                             GPU appexes) as children of the app (webkit.md)
                                                mps          works around MPSGraph's simulator bugs so graphs run on the
                                                             GPU (mps.md)
                                                script       runs JavaScript from `simrun eval` on the app's main thread;
                                                             loads JavaScriptCore on the first script (scripting.md);
                                                             streams the layer tree while it is watched (inspect.md)
                                                reload       links recompiled Swift files into the running app for
                                                             `simrun reload` (hot-reload.md)
                                                swift        an index of the app's protocol conformances for the Swift
                                                             runtime (launch.md)
                                                tcc          answers for tccd whether the app may use a resource, under SimRun's
                                                             own permissions on the Mac (microphone.md)
                                                audio        muting, and the microphone's source (microphone.md)
                                                motion       CMMotionManager's accelerometer, gyro and device motion
                                                             from the Mac's sensors via simrund (motion.md)
                                                system       what iOS does to the app: URLs, background, notifications,
                                                             permissions, location, web sign-in (system.md)
                                                springboard  runs the runtime's SpringBoard around the app: alerts, banners,
                                                             Home and Lock Screen (springboard.md)
                                            determinism.dylib  the app's own clock and seeded random numbers, only in apps
                                                             launched with one (determinism.md)
                                            SimFramebuffer   fake SimFramebuffer: the render server's display; presented
                                                             IOSurfaces go to the app's window (include/protocol.h)
```

## Two processes

SimRun is an **interface** and a **server**, two roles of one executable.

- **The interface** is what a person opens (`interface/`). It has the menu bar item, the window with all runs ([hub.md](hub.md)) and the
  settings. It hosts no app and knows runs and apps only through the servers' sockets and what is on disk. Quitting it ends nothing.
- **The server** (`SimRun --serve`, `server/`) hosts the apps and their windows. `simrun` and the interface start it when they need one.
- The server is a bundle of its own, `Contents/Helpers/SimRun.app`. With one bundle ID for both, opening SimRun from Finder reached the
  server. The outer executable's `--serve` runs the inner one.
- Both use SimRun.app's settings and caches (`SRDefaults`, `SRAppID`, `SRAppBundle` in `device/environment.h`).

**One interface per user.** It listens on a message port named after its bundle ID. A second one hands over what it was asked to show
and exits. Opened from Finder, the Dock or `open`, SimRun is the interface, and `simrun hub` and the menus of a run's window open it too.

**SimRun and SimRun Dev.** `make` builds SimRun Dev (`dev.simrun.dev`, orange icon, "Dev" in the menu bar). `make RELEASE=1`, which
`tools/publish` and the release workflow use, builds SimRun (`dev.simrun.SimRun`) from the same programs. `src/host/host.mk` decides
both names, and code reads them from the bundle.

| | SimRun | SimRun Dev |
|---|---|---|
| Settings, macOS permissions, login item | `dev.simrun.SimRun` | `dev.simrun.dev` |
| Socket and data, in `~/Library/Developer` | `SimRun` | `SimRunDev` |
| Logs, runs and crashes, in `~/Library/Logs` | `SimRun` | `SimRunDev` |
| Copies of device builds, in `~/Library/Caches` | `dev.simrun.SimRun` | `dev.simrun.dev`: what a changed converter makes isn't for SimRun |
| Device metrics, LaunchServices' databases, shaders | `~/Library/Caches/dev.simrun.SimRun` | the same: expensive, and made by the runtimes and Metal |

The socket decides what a `simrun` may do (`KindOfSocket` in `simrun/client.m`):

| Socket | No server there | An idle server of another version | An idle server of the other kind | One in use |
|---|---|---|---|---|
| Its own kind's default, also without `SIMRUND_SOCKET` | starts its own | replaces it | replaces it | hands over |
| One that is no kind's default, such as a sandbox's | starts its own | replaces it | hands over | hands over |
| The other kind's default | says that it isn't running | hands over | hands over | hands over |

To hand over is to run the `simrun` of that server's app in its place, on the same socket. **Copy for Agent** names the socket of any server but the installed SimRun's. SimRun Dev
doesn't offer to install the `simrun` command, and a build in `build/release` leaves the login item as it is. The window with all runs shows both.

Neither gets the variables of the shell or agent that opens or starts it, except those meant for SimRun ([reference.md](reference.md#environment-variables)).
So a run from the interface has the variables of its Run sheet, not a terminal's. The Watch app run with it has neither, it gets the
server's. `open SimRun.app` in a terminal does pass on its variables, as for any app.

**After `tools/publish`** the interface starts the new version and quits, or does so once its windows are closed. The login item is a
LaunchAgent that starts SimRun through `~/.local/share/simrun/current`, because `SMAppService` keeps the path of the version that registered it.

**The Dock.** Each of them is there only while it has a window open. The server then has the icon of the app whose window is in front. A
click on it brings its windows forward.

**The menu bar item** shows how many apps run. It has a mark while a crash of a person's run hasn't been looked at, or a server doesn't
answer. The mark goes when the crash is opened from the menu, its notification, Ended or the phone, or the app is run again. Crashes come from the
records on disk of the server at the default log. The item doesn't poll: servers announce changes, and it looks around once a minute.
Only a crash of a person's run is notified, while SimRun isn't in front.

## The server

All apps run inside one SimRun process. The `simrun` command line (`src/host/simrun/`, a Foundation-only client)
talks to it over a unix socket (`include/simrund_proto.h`): one request per connection, to run an app or to list,
quit, screenshot or run a script in running ones, list profiles, runtimes and device types, or stop SimRun. `simrun run` passes the
app's argv, the terminal's environment and stdio file descriptors; SimRun adds the simulator environment itself (the
runtime, device type, data container and injected libraries). If no server runs, one
is started, and it exits after 10 idle minutes (`SIMRUND_IDLE`), responsible for itself (macOS asks for and keeps
privacy permissions, such as the microphone's, for SimRun, not for the terminal). It doesn't exit while the phone may see the runs ([remote.md](remote.md#when-the-server-runs)). Each app gets its own window; `simrun run`
exits with the app's status, and Ctrl-C ends the app. An app never outlives its client, nor
SimRun, but it does its window ([below](#runs-and-their-windows)); when simns dies, its daemons and apps are ended and the next launch starts a new one (the `stress` check). An app that has
run before is launched as a fork of a process that dyld has already loaded ([launch.md](launch.md)): a small app has
its content in ~0.2 s, one with 1000 libraries its first layers in ~0.3 s.

A person runs apps from the interface (`hub/apppage.m`, `run/`). It knows them from disk and from the servers, and keeps
no list of its own. `SRApps` (`apps/builds.m`) puts together the builds each server noted beside its log
(`builds/<bundle id>.plist`: the path and the last launch of each, `simrund_builds_dir`), those in the run records of
older servers, and Xcode's (`~/Library/Developer/Xcode/DerivedData/*/Build/Products/*-{iphone,watch}simulator/*.app`). An
app in another app isn't a build of its own, and one that is gone isn't listed. An app is accepted
if it has a top-level `Info.plist` with a `CFBundleExecutable` whose arm64 slice is built for the `IOSSIMULATOR`
platform, or for `IOS` and not encrypted: a device build. A device build runs as a copy converted for the Simulator
(`apps/devicebuild.m`), in `~/Library/Caches/<bundle ID>/DeviceBuilds/<name>-<hash of its path>/`: an APFS
clone of the bundle, without `Watch/`, whose arm64 iOS Mach-Os are thinned to arm64 and marked `IOSSIMULATOR`
(`LC_BUILD_VERSION`; an old `LC_VERSION_MIN_IPHONEOS` becomes one), with a `__RESTRICT` segment renamed (dyld would
ignore `DYLD_INSERT_LIBRARIES`), Info.plist platform keys made the simulator's, and the device signatures and
provisioning profiles replaced by ad-hoc signatures (`codesign`, the loose Mach-Os, then bundles from the deepest up).
A stamp (the app's path, the size and mtime of its `Info.plist`, executable and `_CodeSignature/CodeResources`)
says whether the copy is current; making it takes ~0.3 s for an 85 MB app, on a background queue while the launch
waits in `_preparing`. A simulator build signed with a certificate but without `_CodeSignature` runs as such a copy
too: Xcode leaves the runner of UI tests so when it builds with signing off, and macOS never lets its process start.

**Run With…** (`run/sheet.m`; ⌥⌘R in a run's window opens it for that run) sets the build, the profile, what data to start
with, and the run options: iOS runtime and device, Watch app, arguments and environment variables, and the variables of
[reference.md](reference.md) that a person changes most. The options are kept by bundle ID and profile (`SRRunOptions` in
SimRun's user defaults; a new profile starts with those of the default one) and used by every run from the interface. Apps
launched from the terminal get only what their environment says.

`SRRun` (`run/run.m`) then sends one `run`, as a `simrun` would, with the owner `SimRun`, which makes the run a person's and lets
it go on without its client. `replaces` in it ends the run it takes over from and keeps its window. `data` gives the profile the data of a
saved state, or none. The server first checks that the app can run as asked and makes the copy that a device build runs as, so a wrong device or a deleted
state ends and deletes nothing.
Protocol 4 has all of it. The sheet doesn't offer other data while an older server is in use, which would end runs that the question didn't name.

What goes when data is replaced is `SRDataLoss` (`apps/appdata.m`): the container, app groups and keychain items. Restoring a state deletes just that, and one
question (`run/question.m`) names it with the runs that end, and offers a new profile instead. Only where nothing would be lost, nothing is asked.
If the keychain file that Default shares is damaged, or SimRun doesn't say which runs would end, nothing changes, and a message says why.

## Runs and their windows

A run is one launch of an app (`SRRequest`), with an ID of its own that no other launch gets. These are separate things:

- **How it was launched** never changes: the `run` request, headless or not, and whose run it is. It is a person's if the
  interface started it or its owner (`SROwnerOf`, the program behind the client) is a terminal (`SRIsPerson`), else an agent's.
  `simrun relaunch` repeats the request with what is at the app's path now. ⌘R adds the settings the app has then and the date chosen for it.
- **Who waits for it**: a `simrun run` or `simrun test` in a terminal.
- **Its window.** Closing it never ends the app, and `simrun show` or the overview opens it again. An agent's run and an agent's
  `simrun show` open it behind the window in front. A relaunched app takes over the window's place. Place and size are kept per app and device (`SRRunWindows` in
  SimRun's user defaults). A window that was asked for comes up after 5 seconds also when the app has drawn nothing yet.
- **Who uses it.** Commands, scripts, a person's clicks and keys count as use. A window that is open, pictures and remote viewers
  don't: they only put off the clean-up ([cli.md](cli.md#launching)).

- **Who controls it.** An agent's run opens for looking: a click, a key and Relaunch do nothing until the person chooses **Take Over**. Commands
  work all the while and don't notice. **Give Back**, closing the window and an ended app let go of the keys, touches and trackpad gestures held in it.
  A phone takes over for itself ([remote.md](remote.md)).

The window's frame (`session/mirrorwindow.m`) says the app's name, the checkout with its branch and, if other runs of the app are from there,
what tells this one apart: profile, device or pid (`SRRunPlace`). **View ▸ Hide Frame** leaves the bare screen, and the frame comes back while
the pointer is at its top. What the frame shows and does is in `server/runwindow.m`, and in the menus too.

The inspector (⌥⌘I, `inspector/inspector.m`) is a panel attached to the window, right of it or left. Where neither side has room the window moves
or shrinks, and gets its place back when the inspector closes. Its tab **Conditions** shows what the app runs under, however it was set, and follows
it: the app tells SimRun when its settings, state or permissions change (`SR_MSG_CONDITIONS` in `include/protocol.h`), so looking wakes no suspended
app and is no use of it. `conditions` in `include/simrund_proto.h` tells the same to other processes. Every change goes the way of `simrun set` and
the commands of [system.md](system.md) (`server/conditions.m`), and only a person in control can make one. The location is that of all apps of this SimRun,
and permissions are kept in the profile, that for the location in all of them, so **Reset Run** leaves both alone. macOS and other runs change permissions too,
so SimRun asks the app for them at every look, and a new right to the location goes to the app's runs in other profiles, also suspended ones. A new date for the app waits for its next launch.

**Layers** ([inspect.md](inspect.md)) asks the app for its layers while it shows. **Data** has the run's profile, the saved states of the app and
its keychain items ([keychain.md](keychain.md)). **Log** follows the file with the app's output and has none for a run that a terminal waits for.
Data and Log need nothing from the app, so they also work without scripts and after it has ended.

Whatever replaces or deletes data asks first (`run/question.m`, the same question for the Run sheet and the tab Data). The question names the profile,
what goes, the app groups it shares with others and the runs that will end, and offers a new profile instead. Only what it named may go:
the `run` request that follows lists the runs that may end in `ends`. If another run has started there meanwhile, nothing changes.

When an app fails by itself, its window stays, with the last picture and the reason (`session/stateview.m`). **Copy for Agent** copies
what runs and how it was launched, the commands that set its conditions, and after a crash why and where, without the values of arguments and
variables (`crash/foragent.m`). ⌘R starts the app again in it, ⌘Q and ⌘W close it.
The next run of the same app and profile takes it over too.

An app runs once in a profile. Every launch passes `prepare:otherwise:` (`server/launch.m`), which looks for another one there. `simrun run
--detach` and `relaunch` then fail, and ⌘R in an ended window and the Run sheet open the window of the run there is. A launch
that a command waits for is let through: two `simrun test` of one app run side by side in the profile `test`.

⌘Q in a run's window quits that app. It asks first if a command waits for the app or, in an agent's run, a command has used it in the last 15 minutes. Quitting
SimRun itself (the Dock, the app switcher, a quit of all apps) only closes its windows: the apps go on, and SimRun with them, without a Dock icon.
`simrun stop`, `retire`, SIGTERM, 10 idle minutes and logging out end it.

The last 50 runs, and the last 50 of a person's runs before them, are kept in `runs/` next to SimRun's log, with the build, the checkout, the reason they ended and their last picture, for
other processes to read (`simrund_runs_dir` in `include/simrund_proto.h`, `server/record.m`).

## Headless apps

`simrun run --headless` (or `SIMRUN_HEADLESS=1` in `simrun`'s environment) runs an app with nothing on the screen, so
that apps can run in the background and many at once (agents or CI working in parallel) without taking the screen,
the keyboard focus or the clipboard from each other or from whoever is using the Mac. The app is the same, and `screenshot`, `eval` (accessibility, taps and typing go to the
app, never through the Mac's mouse or keyboard) and `inspect` work as usual. What changes is in SimRun:

- **Fewer frames.** While nobody watches, at most 20 a second are drawn ([render.md](render.md#frames-nobody-watches)).
- **No window** until someone opens it. SimRun isn't activated, and frames aren't put on the window's layer.
- **No Dock icon.** SimRun is an accessory app while it has no window open.
- **A pasteboard of its own.** UIPasteboard's general pasteboard and the named ones are private Mac pasteboards for
  that app (`dev.simrun.pboard.<pid>.<name>`, released when it exits), not the Mac's clipboard: a script that copies
  doesn't overwrite what the user copied, nor what another headless app did.
- **No open and save panels.** A document picker waits, as a panel would wait for the user, for `simrun pick` to
  answer it with files (`simrun pick MyApp` says what it takes); `simrun run --pick <files or folders>` gives the
  app's pickers their answer up front ([docpicker.md](docpicker.md#choosing-without-a-panel)). Either works for
  apps with windows too.

`simrun list` marks apps without a window as headless. Opening one in the overview shows
its window, and changes nothing else: it keeps its pasteboards, and closing the window leaves it running. A person who controls it can switch it to
the Mac's clipboard in the frame's menu, for that run and until they give it back.
Sound still plays on the Mac's output; `--mute` silences an app, and `--mic` gives it a file (or what the Mac plays)
to record instead of the Mac's microphone ([microphone.md](microphone.md)). Instances of one app running at the same time share its data container unless
they run in different profiles (`-p`).

## Runtimes

SimRun finds the installed iOS runtimes the way Xcode does, with `xcrun simctl list runtimes` (with an installed Xcode's
`DEVELOPER_DIR` when xcode-select points at the Command Line Tools, which have no simctl): they can be mounted
under `/Library/Developer/CoreSimulator/Volumes` (disk images), under `/private/var/run/com.apple.security.cryptexd/mnt`
(cryptexes) or installed in `/Library/Developer/CoreSimulator/Profiles/Runtimes`; those places are scanned only when
simctl can't be run. A root has one spelling everywhere, its real path (`SRRuntime`): CoreText doesn't load the Chinese and
Japanese fonts of a cryptex by `/var/run/…`, and LaunchServices' database is only for processes with its root. SimRun has a runtime of its own: `SIMRUN_RUNTIME_ROOT`, else the one chosen in the **Settings** (a build
version, `SRRuntimeBuild` in its user defaults), else the newest installed iOS runtime that runs an iPhone of the usual size. It is read once at start, so a
new choice takes effect when the server restarts; the Settings say so while the two differ. Its `simns --serve`, and with
it the shared daemons (notifyd, cfprefsd, containermanagerd, trustd, securityd, nsurlsessiond, geod, locationd, systemsoundserver-simd), runs from that runtime.

An app can run on another installed runtime (Run With… ▸ System, or `simrun run --runtime`). SimRun then starts a second `simns --serve` from that runtime the first time it is needed, publishes the
same host services (IOSurface, Metal, pasteboard, file panels) in it, and gives the app a namespace there, so an app never talks to
another runtime's daemons. Either way the server sets the runtime variables (`DYLD_ROOT_PATH`, `SIMULATOR_ROOT`,
`SIMULATOR_RUNTIME_VERSION`, …) itself. Extra simns stay
until SimRun quits. An app whose executable needs a newer iOS than its runtime (the arm64 slice's minimum OS, which
dyld enforces) isn't started: the interface shows why, `simrun run` prints it. All runtimes share the data directory (app containers, keychain, app groups, preferences); apps on
two runtimes at once means two cfprefsd instances over the same files. containermanagerd has a database per runtime ([simns.md](simns.md)).

A watchOS app runs on a watchOS runtime: its own (Run With…, `simrun run --runtime`), else
`SIMRUN_WATCH_RUNTIME_ROOT`, else the newest installed. Its platform's `simns` and libraries are SimRun's `lib/watchos/`
copies ([watchos.md](watchos.md#simruns-libraries-for-watchos)); the runtime is otherwise like any other. An app isn't
started on a runtime of another platform.

## The paired watch

SimRun is one iPhone (its own iOS runtime's `simns`) and one Apple Watch (a watchOS runtime's `simns`), each with its own
`SIMULATOR_UDID` and device data directory (the watch's is `<data>/Devices/AppleWatch`). When both are up, SimRun joins
their `ids_simd` relays and runs `simpair` in each to pair them through NanoRegistry, as CoreSimulator pairs a device
pair; `wcd.dylib`, inserted into `wcd`, answers what WatchConnectivity would ask LaunchServices and Carousel. An iPhone
app with a Watch app in it can run that on the watch too (Run With…, `--with-watch-app`; [pairing.md](pairing.md)).

## Devices

What device an app runs as comes from a CoreSimulator device type (a `.simdevicetype`, installed with Xcode). Its
`capabilities.plist` is what libMobileGestalt answers from in a sim process, found through `SIMULATOR_CAPABILITIES`:
the model, Dynamic Island, screen corner radius, home button, artwork traits for asset selection and so on. Without
it, MobileGestalt falls back to its defaults (no Dynamic Island, among others). The device type also gives
`SIMULATOR_MODEL_IDENTIFIER`, `SIMULATOR_PRODUCT_CLASS` and the screen, `SIMULATOR_MAINSCREEN_*`. That screen is the
display the app renders into, its scene's size, and its window. The safe area and the places of bars are SpringBoard's for
the device ([fidelity.md](fidelity.md#the-devices-metrics)).

The device types an app can use are the ones its runtime supports, as `simctl list runtimes` lists them (without
simctl: the installed ones whose runtime version range includes the runtime). The default is `SIMRUN_DEVICE`
(identifier or name) if the runtime supports it, else the newest supported iPhone with a 1206×2622 screen (a 6.3-inch
Pro, preferably), else the newest supported iPhone. Run With… ▸ Device picks another for one app, `simrun run --device` for one launch from
the terminal; `simrun devices [--runtime …]` lists a runtime's device types. On a watchOS runtime the default is the
newest supported Apple Watch, and the scene's safe area is Carousel's for the display ([watchos.md](watchos.md)).

## Data containers

Each app has its own **data container**, like an iOS sandbox container: its HOME (Documents, Library — preferences,
caches, cookies, WebKit data — and tmp) is `~/Library/Developer/SimRun/data/Containers/Data/Application/<bundle id>/`
(the executable's name for a bare binary). What is managed centrally stays in the shared data directory `data/`
(`SIMULATOR_SHARED_RESOURCES_DIRECTORY`): the default profiles' [keychain](keychain.md) and app group containers
(`Containers/Shared/AppGroup/`, served by the runtime's containermanagerd to apps entitled to the group), and the shared
daemons' state. On the app's page, Default's
menu has Show in Finder and Delete Data… (deletes the container; the default profile's keychain items and app group
containers, which are outside it, are kept). Containers are a convention, not a sandbox: apps run as you, unless run with `--sandbox` ([isolation.md](isolation.md)).

An app can have more containers than its default one: **profiles**. `simrun run --profile <name>` runs the app with
the container of that profile,
`data/Containers/Data/Profiles/<bundle id>/<name>/`, created on first use; no profile (or `default`) is the default
container. Profiles are per app: two apps' profiles of the same name have nothing to do with each other. So one app
can run several times at once, one instance per profile, each with its own documents, preferences and caches; each
gets its own window, titled "<app> — <profile>" (and log), and `SIMRUN_PROFILE=<profile>` in its environment. Its app groups,
keychain and test purchases are its own too. The first two are in the container's `Library/SimRun/Shared/<iOS|watchOS>`,
which `SIMRUN_SHARED` names for the app and its extensions. So two apps share a group only in their default profiles. All
profiles still share what the shared daemons keep, such as the permission for the location. The app's page lists its profiles, runs it in
any of them and deletes them with their run options (not while the app runs in them); Run With… makes new ones. ⌘R in a
profile's window relaunches it in that profile. `simrun profiles [bundle id]` lists apps' profiles, `simrun profiles
delete` deletes some, and the commands for a running app take `--profile` to pick one of its instances.

A profile that only headless runs have used goes by itself once nobody has used it for a week (`SIMRUN_PROFILE_IDLE`):
agents make one for each thing they look at. One made in Run With…, or used once by a run that wasn't headless, stays. The shared
cfprefsd remembers the preferences of a deleted container by its path. So SimRun restarts it, but only when an app is
about to run in a profile of the same name (`src/host/simrund/server/profiles.m`).

## Layout

| Path | Contents |
|---|---|
| `include/` | Shared headers, the contracts between processes: the viewer wire protocol (`protocol.h`), the simns control protocol, the `simrun` client protocol, the sim2host services' (pasteboard, document picker, privacy, motion) and the keychain store |
| `src/host/` | macOS side: `simrund/` (SimRun.app; one folder per part, imports across folders name the folder: `server/` the process: `simrund.m` (its life), `menus.m`, `simns.m` (its simns processes), `launch.m`, `clients.m` (requests from `simrun`), `detached.m` (what outlives or outwaits a client: detached apps, scripts), `phone.m` (what the phone page does with the runs) and `state.m` (saved states of apps' data); `interface/` the other process: one per user, menu bar item, settings, login item, the simrun command, the server for the phone; `hub/` the window with all runs and the pages of apps; `device/` the simulated iPhone and Apple Watch: runtimes, device types, data containers, where SimRun's pieces live, the pair; `sim2host/` the Mac-side services each simns publishes to the apps: IOSurface + Metal (`gpuhost`), pasteboard, file panels for document pickers, privacy permissions, motion sensors; `apps/` the builds and data of apps, device builds' simulator copies; `run/` how a person starts an app: its options, the Run sheet, Run App…; `session/` a running app: its launch, templates, session and window; `crash/` why an app died; `isolation/` the sandbox profile; `inspector/` the panel beside a run's window: conditions, layers, data, log; `remote/` the page for a phone, over WebRTC, [remote.md](remote.md)), `simrun/` (the `simrun` command line and its MCP server, [cli.md](cli.md)) |
| `resources/` | SimRun.app's Info.plist and app icon (`AppIcon.icon`, an Icon Composer document) |
| `src/sim/` | Simulator side, one folder per build target: `simns/` (launchd_sim stand-in), `simpair/` (pairs the iPhone and the watch), `simshell/` (asks the runtime's SpringBoard for a device's metrics), `simstore/` (`simrun store` for an app that doesn't run), `simfb/` (SimFramebuffer), and `shims/`, the dylibs inserted into sim processes, again one folder each: `xpcservices/` (xpcservices.dylib), `app/` (app.dylib: its start and module list, and a folder per module: `locale/`, `settings/`, `container/`, `watch/`, `render/`, `scenes/`, `statusbar/`, `keyboard/`, `hid/`, `textinput/`, `pboard/`, `drag/`, `docpicker/`, `keychain/`, `http/`, `webkit/`, `mps/`, `script/`, `reload/`, `swift/`, `tcc/`, `audio/`, `camera/`, `motion/`, `system/`, `springboard/`, `accessibility/`), `camera/` (camera.dylib, AVFoundation capture, which app.dylib's camera module loads into iOS processes; no watchOS copy), `determinism/` (determinism.dylib, the app's own clock and random numbers), `wcd/` (wcd.dylib, in the WatchConnectivity daemon), `containermanagerd/` (containermanagerd.dylib, which keeps containermanagerd from deleting apps' data containers), `cfprefsd/` (cfprefsd.dylib, the preferences of a profile's app groups), `template/` (template.dylib, which stops an app's process once dyld has loaded it, [launch.md](launch.md)), `runningboardd/` (runningboardd.dylib, in the runningboardd beside an app's SpringBoard, [springboard.md](springboard.md)), `xctest/` (xctest.dylib, in the processes `simrun test` runs, [xctest.md](xctest.md)); `common/` is no target: what the libraries share (the process's role, SimRun's services, spawning helpers), compiled into each; built into `lib/`, and again marked for the watchOS Simulator into `lib/watchos/` |
| `tools/` | `hostinput.swift` (synthesize Mac clicks/typing into the viewer), `crash.py` (crash-report backtrace) |
| `tests/` | Test apps (`hello` UIKit, `swiftui`, `hidtest`, `overlays` everything that can be on top of a page, `storyboard` a UIKit app from before scenes, `dragtest`, `webtest` WKWebView, `nettest` the network as an app sees it, `bgdownload` background URLSession, `pickertest` document pickers, `doctest` a document app, `sharetest` the share sheet, `glass` Liquid Glass, `showcase` a SwiftUI tour of everything that works, with its Watch app, `audioplayer` a music player for trying sound, `watchtest` a watchOS app, `wcphone` and `wcwatch` WatchConnectivity between them) and programs (`net/nettest`, `net/nwtest`, `pboard/pbtest`, `keychain/kctest`, `locale/loctest`, `mps/mpstest`, `audio/audiotest` playing and recording, `motion/motiontest` CoreMotion's streams, `containers/containertest` data and app group containers), test bundles for `simrun test` (`xctest/`), what the real Simulator says about an app (`reference/`), and the checks that run them (`check.py`, `checks/`, [checks.md](checks.md)), the comparison with the Simulator (`fidelity/`), launch templates' tests and the launch benchmarks (`launch/`), what the Swift runtime says about types (`swift/`), hot reload's projects and their check (`reload/test.py`), and those of [determinism.md](determinism.md) with `repeattest` (`determinism/`), and those of what iOS does to an app with `systemtest` and `systemuikit` (`system/`) |
| `skills/` | The agent skill (`simrun/`: SKILL.md, which every agent reads whole, so only the core loop is in it, and a file per topic in `reference/`) that SimRun.app carries in `Contents/Resources/skills/` and `simrun skill` prints or installs |
| `docs/` | These write-ups |

## Building

Everything builds into `build/` (`SimRun.app`, which is SimRun Dev, `bin/`, `lib/`, `apps/`, `tests/`, and the objects in `obj/`). `make`
builds SimRun.app, the `simrun` command line (`build/bin/simrun`), the tools and the test programs; `make core` only
SimRun.app and `simrun`, `make host` simrund and `simrun`, `make sim` the sim side, `make tools` the tools,
`make test-apps` the test apps (`build/apps/`; `make showcase` only Showcase), `make test-programs` the test programs
(`build/tests/`), `make tests` both, and `make check` builds and checks all of it ([checks.md](checks.md)). The Makefile has the goals; each part's rules are in a fragment next to it
(`src/sim/sim.mk`, `src/host/host.mk`, `tools/tools.mk`, `tests/tests.mk`) sharing `mk/common.mk`, with the build's
scripts beside it in `mk/`. They make one dependency graph: each source of SimRun's own products is compiled to its own object, with the
headers it read noted, so a change rebuilds only what it touches, and `-j` works across all of it. Rebuilding while SimRun
is open is safe (the bundle is assembled in a staging directory and swapped in with a rename); quit and reopen SimRun
(or `simrun stop`) to pick up the new build. Until then the old SimRun gets no open or save panels
([docpicker.md](docpicker.md#not-supported)).

Requirements: Apple Silicon, Xcode with an iOS Simulator runtime installed (see [Runtimes](#runtimes)).
Apps must adopt the UIScene lifecycle. Developed against macOS 27.2, Xcode 27.1, iOS 27.1 runtime; iOS 27.0 and 18.6 also work (the Showcase and Glass test
apps need iOS 26).
