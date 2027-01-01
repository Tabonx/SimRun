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
  private values, also after it has exited, and then why it did. The frameworks' own messages are left out: launch the app with
  `OS_ACTIVITY_DT_MODE=1` in the environment for them, and with `OS_ACTIVITY_MODE=debug` too for the level debug.
- **To profile an app,** record with `xcrun xctrace record --template 'Time Profiler' --all-processes --time-limit 10s` and look
  at its process. `--attach` finds no app in SkyRoom, neither by pid nor by name.
- **`skyroom crash MyApp`** says again why it crashed last, with the backtrace.
- **`--json`** works with every command. Exit statuses: 0 done, 1 script failed, 2 wrong arguments, 3 SkyRoom isn't running,
  4 no such app, 5 timed out, 6 the app exited or crashed, 7 it couldn't be started, 8 the change needs a relaunch.

If `skyroom` isn't on `PATH`, use `~/.local/bin/skyroom` or `/Applications/SkyRoom.app/Contents/Helpers/skyroom`. Don't use a
build in a SkyRoom checkout, it may be old: `skyroom status` shows which SkyRoom you have.

## Options of `skyroom run`

- Arguments after the app's path are the app's. It gets your shell's environment.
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

## Limits

- An app linked with the SDK of iOS 27 or later must use scenes: a SwiftUI `App`, or a UIKit app with a `UIScene` configuration.
- watchOS apps don't run. An iPhone app runs without the Watch app in it.
