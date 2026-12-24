# springboard — what iOS shows over an app

Permission alerts and notification banners are SpringBoard's. With `springboard=on` SimRun runs the runtime's own
SpringBoard for the app, and they look and behave as in the Simulator:

```bash
simrun run --set springboard=on MyApp.app       # or in a running app: simrun set MyApp springboard=on
simrun eval MyApp "
  await app.getByRole('button', { name: 'Allow microphone' }).tap();
  await springboard.getByRole('button', { name: 'Allow' }).tap()"
```

It is off by default: an app that asks is allowed at once, and no banner is drawn ([system.md](system.md#permissions)).
Even when it is on, SpringBoard starts only when an app first needs it. That takes about 6 s and 6 s of CPU time, on a new
device 17 s, since LaunchServices first learns of the system's apps.

| | |
|---|---|
| Permissions | notifications, camera, microphone, contacts, photos, speech recognition. The answer is kept as `simrun privacy` shows it, and `simrun privacy MyApp reset all` has the app ask again |
| Banners | for an app in front that wants one, and for any in the background. A tap opens the app, a long press shows the actions, a reply takes text |

Scripts reach them through `springboard`, which has the locators of `app` ([scripting.md](scripting.md)), and
`springboard.snapshot()`. A screenshot shows them too.

## How it works

The code is in `src/sim/shims/app/springboard`. `client.m` runs in the app, `shell.m` in SpringBoard, and `link.m` carries
operations ([system.md](system.md)) between them.

1. The app starts SpringBoard as its child process, in its own simns namespace. SpringBoard finds the app's render server
   there and draws into the same display, over the app.
2. `shell.m` hides SpringBoard's Home Screen, wallpaper and status bar, which would cover the app. It cuts the loops in
   which SpringBoard restarts processes that never come up here.
3. A touch goes to whoever drew the topmost context under it, SpringBoard or the app (`hid.m`).
4. SpringBoard's data is in the app's container, in `Library/SimRun/SpringBoard`. So each app and profile has its own
   SpringBoard, and it ends with the app.

SpringBoard wants daemons that would confuse an app: lsd, runningboardd, installd and others. simns runs them but shows them
to SpringBoard and its helpers only (`kShellDaemons` in `simns.c`). The app starts tccd and usernotificationsd itself,
in its own namespace, with empty records each time.

launchd knows the services of a job before the job runs, and SpringBoard looks up its own while it starts. The app
therefore declares them first (`SIMNS_MSG_DECLARE`).

**Permissions.** tccd puts the question and SpringBoard shows it, with the app's name from LaunchServices, where `shell.m`
registers the app. The records stay those of `tcc.m`: tccd only asks.

**Notifications.** The app talks to usernotificationsd under its own identity, because SpringBoard may not ask in its name.
The records stay those of `system/notifications.m`. SpringBoard opens an app with the user's response through
`UNSApplicationLauncher`, which `shell.m` has the app do.

## Not supported

- Calendars, reminders, tracking and location: an app is answered as without SpringBoard.
- The photo alert has no preview of the library, and the second step of the contacts alert isn't shown.
- The Home Screen, Control Center, the app switcher, the lock screen, notification service and content extensions.
