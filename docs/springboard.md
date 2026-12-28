# springboard — what iOS shows around an app

Permission alerts, notification banners, the Home Screen with its widgets, Live Activities and the Lock Screen are
SpringBoard's. With `springboard=on` SimRun runs the runtime's own SpringBoard for the app, and they look and behave as in
the Simulator:

```bash
simrun run --set springboard=on MyApp.app       # or in a running app: simrun set MyApp springboard=on
simrun eval MyApp "
  await app.getByRole('button', { name: 'Allow microphone' }).tap();
  await springboard.getByRole('button', { name: 'Allow' }).tap()"
```

UI tests have it on ([xctest.md](xctest.md#ui-tests)). Elsewhere it is off by default: an app that asks is allowed at once,
and no banner is drawn ([system.md](system.md#permissions)). Even when it is on, SpringBoard starts only when an app first
needs it. That takes about 5 s and 4.5 s of CPU time, in a new data directory 8 s and 17 s, and once per runtime on a Mac 15 s and
33 s, since LaunchServices first learns of the system's apps. It works with the runtimes of iOS 26.5, 27.2 and 27.3.

| | |
|---|---|
| Permissions | notifications, camera, microphone, contacts, photos, speech recognition, location. The answer is kept as `simrun privacy` shows it, and `simrun privacy MyApp reset all` has the app ask again |
| Banners | for an app in front that wants one, and for any in the background. A tap opens the app, a long press shows the actions, a reply takes text |
| Home Screen | `simrun background` shows it with the app's icon, `foreground` or a tap on the icon opens the app. A long press on the icon has its quick actions and widget sizes. Pages, edit mode and the widget gallery work |
| Widgets | added on the Home Screen and kept there over launches. A tap opens the app with the widget's URL, a button performs its App Intent and the timeline is loaded anew |
| Live Activities | in the Dynamic Island on the Home Screen (iOS doesn't show an activity there while its app is in front), a long press expands them. On the Lock Screen and in the Notification Center too |
| Lock Screen | `simrun lock` shows it, a swipe up unlocks |
| Notification Center, Control Center | a swipe down from the left or the right part of the top edge, over the app too, whose touch is then cancelled |

Scripts reach them through `springboard`, which has the locators of `app` ([scripting.md](scripting.md)), and
`springboard.snapshot()`. A screenshot shows them too.

```bash
simrun background MyApp
simrun eval MyApp "
  await springboard.getByRole('element', { name: 'MyApp' }).longPress();
  await springboard.getByRole('button', { name: 'Small widget' }).tap();
  console.log(await springboard.snapshot())"
```

After the first change a widget's text stands still, and later ones show late. That is iOS 27.2 in the Simulator, which
does the same: go by `springboard.snapshot()`, which has the text of now.

## How it works

The code is in `src/sim/shims/app/springboard`. `client.m` runs in the app, `shell.m` in SpringBoard, and `link.m` carries
operations ([system.md](system.md)) between them. `home.m` shows the Home Screen, the Lock Screen or the app.

1. The app starts SpringBoard as its child process, in its own simns namespace. SpringBoard finds the app's render server
   there and draws into the same display, over the app.
2. `home.m` hides SpringBoard's Home Screen, wallpaper, island and status bar while the app is in front, and has the app
   come to the front where SpringBoard would launch it. `shell.m` cuts the loops in which SpringBoard restarts processes
   that never come up here.
3. A touch goes to whoever drew the topmost context under it, SpringBoard or the app (`hid.m`). SpringBoard's system
   gestures see every touch and take it when they recognize one (`content.m`).
4. SpringBoard's data is in the app's container, in `Library/SimRun/SpringBoard`. So each app and profile has its own
   SpringBoard, and it ends with the app.

SpringBoard wants daemons that would confuse an app: lsd, runningboardd, installd and others. simns runs them but shows them
to SpringBoard and its helpers only (`kShellDaemons` in `simns.c`). The app starts tccd and usernotificationsd itself,
in its own namespace, with empty records each time.

SpringBoard of iOS 27.3 asks backboardd what kind of display it has and tells it the display's name, without which it shows
no menus and finds nothing accessible. `shell.m` answers the one and passes the other to the app's render server.

launchd knows the services of a job before the job runs, and SpringBoard looks up its own while it starts. The app
therefore declares them first (`SIMNS_MSG_DECLARE`).

**Widgets and Live Activities.** For an app with a widget extension the app also starts chronod and liveactivitiesd, and
linkd once the Home Screen is shown, if the extension has App Intents. They start the extension and WidgetRenderer, which
draws, through runningboardd. That submits a job to launchd, so simns runs jobs ([simns.md](simns.md#jobs)), and
`runningboardd.dylib` gives them the app's environment. WidgetRenderer draws straight into the display, inside a view of
SpringBoard. `content.m` passes it the touches there and asks it for its accessibility elements.
chronod keeps its database in the folder for shared resources, so it gets one of its own: SpringBoard waits for chronod, and
the chronods of several apps would wait for each other's lock on one database.

The menu of the app's icon doesn't change while it is open, so `simrun background` returns once chronod has asked the
extension for its widgets. That takes 1 s, and up to 7 s for a debug build on a busy Mac. It waits 15 s at most, which an
extension that crashes at its start uses up.

lsd needs 10 s of processor time to register the runtime's 700 apps and extensions, and has containermanagerd make a container
for each. It saves what doesn't depend on the data directory as `SystemDataOnly-<database>`. `lsd.dylib` keeps the first of
those for every SimRun on the Mac, in `~/Library/Caches/dev.simrun.SimRun/LaunchServices` (`SIMRUN_LAUNCH_SERVICES`), for
each build of a runtime and its path. In a new data directory lsd finds a copy as its database, and the runtime's apps have
no containers there.

LaunchServices is one for all profiles and has the container of the profile that ran the app last. SpringBoard and the
processes around it therefore take the containers from the app's own record (`xpcservices.dylib`), or two profiles would show
each other's widgets. iOS 26 starts an extension without a container, so `runningboardd.dylib` names it.

While the Home Screen or the Lock Screen is shown the app isn't suspended: its process is the display server that
SpringBoard draws with.

**Permissions.** tccd puts the question and SpringBoard shows it, with the app's name from LaunchServices, where `shell.m`
registers the app. The records stay those of `tcc.m`: tccd only asks. The location's question and record are locationd's.
It runs for all apps, so `locationd.dylib` passes the question to the app (`system/location.m`), and that to its SpringBoard.
The contacts alert goes on in ContactsUI's own app, which `runningboardd.dylib` starts and which draws in SpringBoard's window.
It tells contactsd which contacts the user chose, and `tccd.dylib` tells contactsd which app may see only those.

**Notifications.** The app talks to usernotificationsd under its own identity, because SpringBoard may not ask in its name.
The records stay those of `system/notifications.m`. SpringBoard opens an app with the user's response through
`UNSApplicationLauncher`, which `shell.m` has the app do.

## Not supported

- Calendars, reminders and tracking: an app is answered as without SpringBoard.
- The photo alert has no preview of the library and the location alert no map.
- The wallpaper is black: PosterBoard would take 300 MB and 30 s of CPU time.
- Editing a widget: its configuration can't be changed and is the defaults of its intent ([system.md](system.md#widgets)).
- Other apps on the Home Screen don't open, and their widgets aren't there. Spotlight and the app switcher don't open.
- The swipe up from the bottom of the app, as `simrun background` does it.
- Notification service and content extensions.
- On iOS 26.5 two SpringBoards at once, as with two profiles: when one starts, the other loses its connection to the IOSurface
  service and ends. It starts again when it is needed, but a widget just put on its Home Screen may be gone.
