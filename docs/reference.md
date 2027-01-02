# Reference

`skyroom help <command>` describes a command and its options, `skyroom help all` every one. How agents use them is in the skill
(`skills/skyroom`). This page has what the help leaves out.

## Behavior of commands

- `run` without `--detach` belongs to its terminal: the app ends with it. A client that goes away before a detached app is usable
  ends the app too.
- With `--detach`, an app that has drawn nothing within `--timeout` is quit. One that runs but doesn't show the `--wait-for`
  element stays, to be looked at.
- An app nobody has used for 30 minutes is quit (`SKYROOM_APP_IDLE`). It isn't while its `skyroom run` waits, nor while a person
  watches it and for 5 minutes after. A window that an agent opened counts once a person has brought it to the front.
- A detached app's output is in `apps/<app>[-<profile>].log` beside SkyRoom's log. `app.dylib` has stdout written line by line,
  because C would keep back what goes to a file until 4 kB are full.
- `screenshot` waits until nothing moves, at most 2 s, or 40 s with a slow clock, and warns if something still did. With `--now` it doesn't look, and `moving` is left out.
- `diff` compares one pixel per point. A place has changed if a pixel differs by more than 16 %, or a line of 40 points or a block
  of 5 by 5 by more than 5 %. Antialiasing stays below that. A caret that was left out is listed, since a lone `|` in large type
  looks the same. `--exact` has a tolerance of 4 of 255.
- `skill install` replaces only a directory that holds its own skill, never a symbolic link that isn't its own. A copy doesn't
  follow SkyRoom's updates.

## Exit statuses

| Status | `error.code` | |
|---|---|---|
| 0 | | done |
| 1 | `script_failed`, `no_log`, `no_crash`, `no_such_state`, `ios_only`, `failed` | a script threw, a macOS app can't do that yet, two pictures differ, or something else went wrong |
| 2 | `usage` | wrong arguments |
| 3 | `not_running` | SkyRoom isn't running |
| 4 | `no_such_app`, `ambiguous_app` | no running app matches, or several do |
| 5 | `timeout` | out of time |
| 6 | `app_exited` | the app exited or crashed, or had already |
| 7 | `launch_failed`, `already_running` | it couldn't be started |
| 8 | `needs_relaunch` | `reload`: the change needs a build, and the app isn't from `skyroom build` |

`run` without `--detach` exits with the app's status, 128 + the signal after a crash.

## JSON

With `--json` a command prints one object on stdout. `test` prints one for each test and a summary. `inspect --watch` and `logs
-f` don't take it.

| Command | Fields |
|---|---|
| `run --detach`, `relaunch` | an app, with `launchMs` |
| `list` | `apps`; with `--all` `servers`: `pid`, `socket`, `folder`, `memory`, `apps`, `error`, and `simulators`: `udid`, `name`, `runtime`, `deviceSet`, `apps`, `runningSeconds`, `memory`, `owner`, `folder` |
| `build` | `status`, `ms`, `diagnostics`: `kind`, `message`, `path`, `line`, `column`, `output`, `products`, and if it took `xcodebuild`: `xcodebuild` (why), `log` |
| `reload` | `files`, `ms`, `compilerMs`, `changed`, `needRelaunch`, `startOver`; if it built: `relaunched`, `because`, `buildMs`, `diagnostics` |
| `eval` | `value`, `console`, `warnings`, `snapshot`, `recording`: `video`, `sheet`, `frames`, `seconds`, `warning` or `error` |
| `crash` | `crash`: `time`, `summary`, `text`, `path`; with `--list` `crashes` |
| `logs` | `log`: its path, `lines`, `before`: how many earlier lines it left out, if any; `app`, `exit` if the app has exited |
| `quit`, `screenshot`, `skill` | `quit`, `warning` if the app hung or its process is still there; `path`, `moving`; `path`, `text` |
| `sheet` | `sheets`: the pictures it wrote |
| `diff` | `changed`, `regions`: `x`, `y`, `width`, `height` (points), `pixels`, `most` (of 255), `carets`: the same |
| `pick` | `chosen`, `cancelled`; without paths `picker`: what the open one takes, or null |
| `inspect` | `layers`; with `--at` those at the point, each with its `screen` frame and `seen`, if it is a text or a symbol: `color`, `background` and `contrast`, or why it is `unknown`; `elements` and `moving` |
| `state save`, `restore`, `import`, `delete` | `id`, `name`, `profile`, `savedAt`; with `restore --relaunch` an app |
| `state list` | `states`: the same |
| `capture` | `folder`, `page`, `sheets`, `pictures`: `name`, `state`, `device`, `size`, `settings`, `picture`, `moving`, `error`, `changes`, `new`, `notes`; `failed`, `changed`, `seconds` |
| `profiles`, `profiles list`, `profiles delete` | `apps`: `id`, `profiles`, `lastUsed` (a date by profile); `deleted` |
| `runtimes` | `runtimes`: `name`, `version`, `build`, `root`, `current` |
| `devices` | `devices`: `name`, `identifier`, `width`, `height` (pixels), `scale`, `default` |
| `openurl`, `push`, `notifications tap` | an app, if it was launched for it |
| `notifications` | `permission`, `badge`, `pending` and `delivered`: `id`, `title`, `body`, `next` or `date` |
| `privacy` | each service: `allowed`, `denied`, `limited`, `write-only`, `not asked` or `only while in use` |
| `status` | `running`, `app` (the SkyRoom.app this `skyroom` belongs to), `pid`, `runtime`, `appCount`, `misfits`: by system, the methods SkyRoom couldn't replace there since it started, each after the part of `src` that wanted to |

- **An app** has `pid`, `name`, `executable`, `path`, `bundleID`, `profile`, `platform`, `device`, `runtime`, `headless`, `ready`,
  `owner`, `folder`, `runningSeconds`, `unusedSeconds`, with `list --all` `memory`, `log` if it was detached, and `lacks`: what
  it runs without, of a macOS app ([macos.md](macos.md)) or of SkyRoom (`misfits`). `ready` stays false for one that never draws.
- **A failure** has `error`: `code`, `message`, and where they apply `app` (it still runs), `log`, `logTail`, `exit` and `lacks`.
- **An exit** has `reason`, `pid`, `process`, `status` or `signal`, and after a crash `why`, `where`, `backtrace` and `report`, as
  far as they are known.

## Sandbox

`--sandbox` (`SANDBOX=1`) confines an app, or tests, to what a phone would give them.

| | With `--sandbox` |
|---|---|
| Its data container, `/dev`, the default profiles' app groups and keychain file, the display's metrics | read and write |
| Other apps' containers and profiles | nothing |
| `/Users`, `/Volumes`, `/tmp`, `/var/folders`, and Unix sockets in them | nothing, but whether a path exists |
| The rest of the Mac: the system, the runtime | read |
| Files picked in a file picker, the recording of `--record` | read and write |
| Files named in the arguments, `--mic`, `--camera`, `--insert`, `--replay`; the products of tests | read |
| Files named in `addmedia`, `widgets -o` and `store use` | read and write, until the command ends |
| The network, SkyRoom's services | as without |
| Signals | only to itself and the processes it started |

- A process can only sandbox itself, and SkyRoom's libraries load before the app's code could. So SkyRoom starts `simbox`, which
  applies the profile and becomes the app with `execve`. dyld would apply the app's `DYLD_` variables to `simbox` too, so they
  travel as `SIMBOX_DYLD_`.
- The app's helpers are its children and are confined with it. The shared daemons are not.
- A confined app can read another app's group container in the default profile. The runner of UI tests can reach SkyRoom, which
  could start others unconfined.
- What an app was refused: `/usr/bin/log show --last 5m --predicate 'sender == "Sandbox" AND eventMessage CONTAINS "MyApp"'`.
- `SANDBOX=1 make check` confines the other checks' apps. `isolation` and `camera` fail then, as they should.

## Crashes

- The backtrace is macOS's: ReportCrash symbolicates Simulator processes too. Its report takes 0.5 s on an idle Mac and 40 s on a
  very busy one. SkyRoom gives up after 20 s. macOS writes five at a time and drops what crashes meanwhile.
- macOS keeps 25 reports for one executable name, and deleting them doesn't make it write more: it counts in the memory of
  `osanalyticshelper`, a process of its own. Beyond that it saves a crash with a new backtrace in place of one that it has
  twice, and only marks the report that it has of any other. SkyRoom shows that one and says so. If there is none, run the app under
  another name, or under lldb.
- An exception is shown where it was thrown. Its reason, and the managed frames of .NET, are taken from the app's log, as macOS's report
  leaves them out for Simulator processes. So `run` without `--detach`, whose app writes to the terminal, has them only there.
- What the app writes with `Logger` and `os_log` is in its log too (`src/log/log.m`), a message up to about 32 KB, where libtrace cuts it.
  The frameworks' own goes nowhere in an iOS app, as there is no logd, and to the Mac's log in a macOS app. `OS_ACTIVITY_TOOLS_PRIVACY`,
  which SkyRoom sets, has libtrace write out private values, in the Mac's log too, as when Xcode runs an app.
- Any signal counts but SIGTERM, SIGINT, SIGHUP, SIGPIPE and SkyRoom's own SIGKILL. The newest 50 are in `crashes/` beside SkyRoom's
  log.
- `tools/crash.py <process>` prints the latest report of any process, such as a daemon.

## Environment variables

The server reads `SKYROOM_*`, `SKYROOMD_*` and `SIMNS_*` when it starts, from the `skyroom` that starts it. An app gets the
environment of its `skyroom run`, or of its Run sheet. Neither gets the variables of the shell that opened the interface.

| Server | Effect |
|---|---|
| `SKYROOMD_SOCKET`, `SKYROOM_DATA`, `SKYROOMD_LOG` | the socket, data directory and log of a server of its own, as `tools/sandbox` sets them. A log over 10 MB is moved to `.old` |
| `SKYROOM_RUNTIME_ROOT` | the default runtime, instead of the Settings'. `run`, `test`, `capture`, `devices` and `runtimes` go by their own, whatever the server was started with |
| `SKYROOM_DEVICE` | the default device type, by identifier or name |
| `SKYROOM_LAUNCH_SERVICES`, `SKYROOM_SHADERS`, `SKYROOM_METRICS` | folders for what the runtime takes long to make (default in `~/Library/Caches/com.tabonx.skyroom`) |
| `SKYROOMD_IDLE`, `SKYROOM_APP_IDLE`, `SKYROOM_PROFILE_IDLE` | seconds until an idle server quits (3600), an unused app is quit (1800), a profile that only headless runs used is deleted (a week); 0: never |
| `SKYROOMD_PERMISSIONS=microphone:denied,camera:denied,audio-capture:authorized` | pretend macOS gave SkyRoom these (`denied`, `authorized`, `restricted`, `undetermined`), never asking it |
| `SKYROOMD_MOTION=none`, `SKYROOMD_CAMERA=none` | a Mac without motion sensors, without cameras |
| `SIMNS_QUIET=1` | leave simns's lookups (`OK`, `MISSING`) out of the log. They show what an app needs |
| `SIMNS_DAEMONS=a,b` or `none` | the daemons simns may launch |
| `SIMAPP_EXTRA_INSERT=x.dylib` | insert it into apps started from the window (`skyroom run --insert` for one launch) |
| `SKYROOM_DEBUG_STALL=ms`, `SKYROOM_CHROME_DEMO=secs` | testing: block the main thread every 100 ms; show and hide a hidden frame |

`SKYROOM_HEADLESS=1` and `SKYROOM_TEMPLATES=0` are read by `skyroom run`: always headless; launch without a template.
With `SKYROOM_ONLY_NEW=1`, as `tools/sandbox` sets it, `run`, `relaunch`, `test` and `capture` refuse a server from before a build.

| App | Effect |
|---|---|
| `AUDIO_MUTE`, `AUDIO_INPUT`, `AUDIO_INPUT_LOOP`, `CAMERA_INPUT`, `CAMERA_INPUT_LOOP`, `CLOCK_RATE`, `CLOCK_DATE`, `RANDOM_SEED`, `NETWORK_RECORD`, `NETWORK_REPLAY`, `NETWORK_CONDITIONS`, `RELOAD`, `SANDBOX`, `SKYROOM_SETTINGS` (one per line) | what the options of `run` set |
| `NETWORK_RECORD_SECRETS=1` | recordings keep credentials |
| `MOTION_POSE=screen`, `upright` or `flat` | where the phone is on the MacBook ([motion.md](motion.md)) |
| `SCENES_W`, `SCENES_H`, `SCENES_SCALE` | another scene size, in points |
| `SYSTEM_BACKGROUND_SECONDS` | how long background tasks may run (30) |
| `SCRIPT_AX_FULL=1` | load all of UIKit's accessibility, as UIKit does ([scripting.md](scripting.md#loading-only-what-the-screen-needs)) |
| `SCRIPT_PRELOAD=1` | load accessibility after the first frame, as `--headless` does |
| `TEXTINPUT_BLINK=1` | the caret blinks in a `--headless` app too |
| `SIMFB_CHECK=1` | report stale pixels, and buffers overwritten while on screen |
| `OS_ACTIVITY_DT_MODE=1` | the frameworks' `os_log` on stderr too, and what macOS says about services it doesn't get |
| `OS_ACTIVITY_MODE=debug` | with it, the level debug too, also the app's |

`<MODULE>_DISABLE=1` leaves a module of `app.dylib` out: `LOCALE`, `STATUSBAR`, `KEYBOARD`, `PBOARD`, `DRAG`, `DOCPICKER`,
`KEYCHAIN`, `NETWORK`, `WEBKIT`, `SCRIPT`, `CAMERA`, `MOTION`, `RELOAD`, `CONFORMANCES`. The app then behaves as in Apple's
Simulator, or as without the daemon. `XPCSERVICES_DISABLE=1` leaves out the shader compiler.

`<MODULE>_VERBOSE=1` traces one to stderr: `HID`, `TEXTINPUT`, `SIMFB`, `SCENES`, `PBOARD`, `DRAG`, `DOCPICKER`, `KEYCHAIN`,
`SYSTEM`, `WEBKIT`, `SCRIPT`, `RELOAD`, `TCC`, `AUDIO`, `CAMERA`, `MOTION`, `LOCALE`, `CONTAINER`, `NETWORK`,
`XPCSERVICES`, `XCTEST`, and `DETERMINISM` (`2`: each step of a manual clock).

## Known gaps

Each document ends with what its part doesn't support. The rest:

- Keys sent as keys (shortcuts, and keys while no text field has focus) are US-positional ([hid.md](hid.md)).
- An iPhone app on an iPad fills the screen, and an iPad app has no window controls.
- Sound plays through the Mac's default output, with no volume of its own. Recording needs a Mac input device even with a file as
  the source.
- Once an app has played a sound its audio output runs until it exits, and coreaudiod keeps the Mac from idle sleep, as in the
  Simulator.
- Background URLSession transfers go on while the app isn't running, but it isn't relaunched when they finish. Two profiles of an
  app share them, as nsurlsessiond knows apps by bundle ID.
- watchOS apps don't run. An iPhone app runs without its Watch app, and its `WCSession` never activates.
- An app without a screen of its own is refused, such as a sticker pack or the container of an iMessage app.
- MPSGraph aborts the app, and Core ML on the GPU can return zeros, as in the Simulator.
- Of app extensions only widgets run. Embedded frameworks are untested.
- Apps without scenes run only if they are linked with an SDK before iOS 27.
