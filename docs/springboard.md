# SpringBoard around an app

With `springboard=on` SkyRoom runs the runtime's own SpringBoard for the app: permission alerts, banners, the Home Screen with
widgets, Live Activities, the Lock Screen, Notification Center and Control Center. How to use them is in the skill's
[ios.md](../skills/skyroom/reference/ios.md). UI tests have it on.

It starts only when the app first needs it. That takes about 5 s, 8 s in a new data directory, and 15 s once per runtime on a Mac.
It works on iOS 26.5, 27.2 and 27.3.

- iOS doesn't show a Live Activity in the Dynamic Island while its app is in front.
- After the first change a widget's text stands still, and later ones show late. The Simulator of iOS 27.2 does the same.
  `springboard.snapshot()` has the text of now.

## How it works

`shims/app/springboard/`: `client.m` runs in the app, `shell.m` in SpringBoard, `link.m` carries operations between them, `home.m`
shows the Home Screen, the Lock Screen or the app.

1. The app starts SpringBoard as its child, in its own simns namespace. SpringBoard finds the app's render server there and draws
   into the same display.
2. `home.m` hides SpringBoard's Home Screen, wallpaper, island and status bar while the app is in front. `shell.m` cuts the loops
   in which SpringBoard restarts processes that never come up here.
3. A touch goes to whoever drew the topmost context under it. SpringBoard's system gestures see every touch and take it when they
   recognize one (`content.m`).
4. Its data is in the app's container (`Library/SkyRoom/SpringBoard`), so each app and profile has its own SpringBoard, which ends
   with the app.

- SpringBoard wants daemons that would confuse an app, such as lsd and installd. simns shows them to it and its helpers only
  (`ShellOnly` in `daemons.h`).
- The app starts tccd and usernotificationsd itself, with empty records each time.
- launchd knows the services of a job before it runs, and SpringBoard looks up its own while it starts. The app declares them
  first (`SIMNS_MSG_DECLARE`).
- SpringBoard of iOS 27.3 asks backboardd what kind of display it has and tells it the display's name. Without that it shows no
  menus and finds nothing accessible.
- While the Home Screen or the Lock Screen is shown the app isn't suspended, as its process is the display server.

## Widgets and Live Activities

- The app also starts chronod and liveactivitiesd, and linkd if the extension has App Intents. They start the extension and
  WidgetRenderer through runningboardd, which submits a job to launchd ([simns.md](simns.md#jobs)). `runningboardd.dylib` gives
  them the app's environment.
- WidgetRenderer draws straight into the display, inside a view of SpringBoard. `content.m` passes it the touches there and asks
  it for its accessibility elements.
- linkd answers chronod and performs a widget's buttons once it has indexed the device's App Intents. Each SpringBoard's
  linkd has a new index, so `linkd.dylib` shows it only the app and the system's frameworks.
- chronod keeps its database among the shared resources. It gets one of its own, or the chronods of several apps would wait for
  each other's lock, and SpringBoard for them.
- The menu of the app's icon doesn't change while it is open. So `skyroom background` returns once chronod has asked the extension
  for its widgets, 1 to 7 s, 15 s at most.
- What the app asks `WidgetCenter` goes to chronod through an object in the app (`widgets.m`), which answers that there are
  none while chronod doesn't run. So after a relaunch a widget saved on the Home Screen counts only once SpringBoard has started.
- iOS 26 starts an extension without a container, so `runningboardd.dylib` names it.

## The app's icon

`look.m` gives SpringBoard the alternate icon and the look of all icons (`skyroom set home-…`). Over the same wallpaper, the
pictures are the Simulator's pixel for pixel on iOS 27.3. Only in Tinted Light, 0.2 % of the pixels differ, by 2 of 255 at most.

- lsd keeps one alternate icon for all profiles. So the name stays in the app's container (`Library/SkyRoom/AlternateIcon`), and
  SpringBoard draws that icon itself instead of asking iconservicesagent, which would ask lsd.
- iOS changes the icon, then tells the user. The app's call returns once they tap OK. Without `springboard=on` it returns at once.
- PosterBoard would keep the look and the wallpaper. `look.m` answers for it from the settings, and what the user chooses in
  Customise becomes settings of the app, until it ends.
- Tinted icons are white without `home-tint`. iOS takes the color the wallpaper suggests, and for a photo that is the color of the
  Lock Screen's clock, not one of the picture. An Apple wallpaper can bring its own: that of iOS 26.5 is blue.
- The icon is gray while iOS draws a new look, for seconds on a busy Mac. `waitForIdle` waits for it, at most its `timeout`.
- `capture --icons` takes all pictures of one run, as each run would start its own SpringBoard.

## LaunchServices

- lsd needs 10 s of processor time for the runtime's 700 apps, and has containermanagerd make a container for each. What doesn't
  depend on the data directory it saves as `SystemDataOnly-<database>`. `lsd.dylib` keeps the first of those for the Mac
  (`SKYROOM_LAUNCH_SERVICES`), for each build of a runtime and its path.
- It is one for all profiles and has the container of the profile that ran last. SpringBoard and its helpers therefore take
  containers from the app's own record (`xpcservices.dylib`).

## Permissions and notifications

- tccd puts the question and SpringBoard shows it. The records stay those of `tcc.m`.
- The location's question is locationd's, which runs for all apps. `locationd.dylib` passes it to the app, and that to its
  SpringBoard.
- The contacts alert goes on in ContactsUI's own app, which `runningboardd.dylib` starts. It tells contactsd which contacts the
  user chose, and `tccd.dylib` tells contactsd which app may see only those.
- The app talks to usernotificationsd under its own identity, because SpringBoard may not ask in its name. A user's response comes
  through `UNSApplicationLauncher`.

## Not supported

- Tracking: answered as without SpringBoard.
- The photo alert has no preview of the library, the location alert no map.
- The alert about a new icon has no picture of it: CoreServicesUIAgent draws that one.
- The wallpaper is a color or a picture (`home-wallpaper`), black by default, and is behind the Home Screen only: PosterBoard
  would take 300 MB and 30 s of CPU time. "Dim wallpaper" in Customise does nothing.
- Changing a widget's configuration.
- Other apps on the Home Screen, Spotlight, the app switcher, and the swipe up from the app's bottom.
  The icon of a UI test's runner is there from then on, as in the Simulator, but opens nothing.
- Notification service and content extensions.
- On iOS 26.5 two SpringBoards at once: when one starts, the other loses its connection to the IOSurface service and ends. It
  starts again when needed, but a widget just added may be gone.
