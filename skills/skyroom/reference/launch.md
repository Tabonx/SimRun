# Launching apps, profiles, logs and crashes

- **`run --detach` returns when the app is usable.** Don't poll or sleep. `--wait-for "Welcome"` also waits for an
  element: a text or a locator. If the app can't start or crashes, the error says why, where, and shows the end of its log.
- **`--headless` keeps the app off the user's screen,** with a clipboard of its own. Leave it and `--mute` out only when
  the user wants to watch: the window then opens behind theirs. They can open any run's window themselves, so don't relaunch
  an app for that; `skyroom show MyApp` opens it. A person can take an app over in its window and use it while you do. Your commands
  still work, but the screen may not be as you left it.
- **Commands take the app's** name, bundle ID, path or pid. `skyroom list` shows what runs. Other apps there may be the user's or
  another agent's. `skyroom list --all` adds other SkyRooms and booted simulators, with who started them and from where.
  `skyroom hub` opens the overview by checkout. Ended shows the latest 50 runs across servers, crashes first.
  A run that ended with its server has no recorded end time.
- **`skyroom logs MyApp`** shows what the app prints and what it writes with `NSLog`, `Logger` and `os_log`, at every level and with
  private values, also after it has exited, and then why it did. Of its web pages it has `console.error`, uncaught exceptions and
  rejected promises, but not `console.log`. The frameworks' own messages are left out: launch the app with
  `OS_ACTIVITY_DT_MODE=1` in the environment for them, and with `OS_ACTIVITY_MODE=debug` too for the level debug.
  `skyroom eval` then doesn't warn of errors that the app logs.
- **`skyroom crash MyApp`** says again why it crashed last, with the backtrace.
- **`--json`** works with every command. Exit statuses: 0 done, 1 script failed, 2 wrong arguments, 3 SkyRoom isn't running,
  4 no such app, 5 timed out, 6 the app exited or crashed, 7 it couldn't be started, 8 the change needs a relaunch.

If `skyroom` isn't on `PATH`, use `~/.local/bin/skyroom` or `/Applications/SkyRoom.app/Contents/Helpers/skyroom`. Don't use a
build in a SkyRoom checkout, it may be old: `skyroom status` shows which SkyRoom you have.

## Options of `skyroom run`

- Options go before the app's path. Arguments after it are the app's: `MyApp.app -- --mute` gives it one that skyroom has too.
  It gets your shell's environment.
- `-p <profile>` gives it data of its own: files, preferences, app groups and keychain. A new name starts with no data.
  All agents on this Mac share one SkyRoom, so always pick a name of your own, and pass `-p` to the other commands too,
  anywhere after the command. It is deleted after a week without use, or by `skyroom profiles delete MyApp 'my-*'`.
  `skyroom eval MyApp "objc.describe(objc.send(objc.send('NSFileManager', 'defaultManager'), 'homeDirectoryForCurrentUser'))"`
  tells the folder of its files.
- `skyroom relaunch MyApp` quits it and runs it again with the same options, also after a rebuild.
- `--while $$` in a script of yours quits the app when the script ends, also when it is killed.
- `-d "iPhone SE (3rd generation)"` picks the device. `skyroom devices` lists them.
- A copy of a Debug app still loads its Swift packages from the build it was copied from. To run an older copy, start it
  with `DYLD_FRAMEWORK_PATH=/full/path/to/copy/MyApp.app/Frameworks skyroom run …`.
- `--sandbox` keeps the app out of the Mac's files, `/tmp` too. Use it for code you don't trust.

## Debuggers and profilers

An app is an ordinary process of the Mac: `lldb`, `sample` and `leaks` take the pid that `run --detach` prints. By name they also
find SkyRoom's helpers and other agents' apps.

- **While lldb holds the app,** scripts time out as if it hung, and a screenshot is the last picture. Look and let go:
  `lldb -p <pid> --batch -o "bt all" -o detach`.
- **A crash stays with lldb.** SkyRoom lists the app as running, and `skyroom crash` has nothing.
- **To stop an app before its code runs,** start `lldb -n MyApp -w` in the background, then `SKYROOM_TEMPLATES=0 skyroom run …`
  with a `--timeout` that covers the time you hold it. lldb can't launch the app itself.
- **`leaks <pid>`** exits with 1 for nearly any app, as the system leaks too: search for your classes. "Not debuggable" does no
  harm. `SKYROOM_TEMPLATES=0 MallocStackLogging=1 skyroom run …` adds where each leak was allocated.
- **Instruments:** `xcrun xctrace record --template 'Time Profiler' --all-processes --time-limit 10s`, then look at the app's
  process. `--attach` finds no app in SkyRoom.

## Limits

- An app linked with the SDK of iOS 27 or later must use scenes: a SwiftUI `App`, or a UIKit app with a `UIScene` configuration.
- watchOS apps don't run. An iPhone app runs without the Watch app in it.
- If `run` says that SkyRoom can't fit some part of itself into the system, it doesn't know that version of iOS or macOS yet. Check
  what has to do with that part in a simulator, or outside SkyRoom, before you blame the app.
