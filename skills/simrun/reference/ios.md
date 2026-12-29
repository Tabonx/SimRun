# What iOS does to an app

Links, push, permissions, location, widgets, purchases, files, camera, appearance, language.

```bash
simrun openurl MyApp 'myapp://item/42'      # also universal links; launches an app that has exited
simrun background MyApp                     # suspends it; foreground, lock, unlock, memory-warning
echo '{"aps":{"alert":"Hi"}}' | simrun push MyApp - --tap
simrun notifications MyApp                  # what is scheduled and has arrived; banners need springboard=on
simrun privacy MyApp revoke camera          # apps that ask are allowed, unless revoked
simrun location MyApp set 50.0875,14.4213   # for all apps; start <place> <place>… moves along a route
simrun widgets MyApp -o widgets --family small   # draws its widgets' timelines into PNGs; without -o lists them
simrun intent MyApp OrderCake cake=Opera    # performs an App Intent, prints its result; simrun intents lists them
simrun intent MyApp OrderCake --options cake   # the entities to choose from, with their ids; cake=op searches
simrun background-tasks MyApp run com.me.sync   # runs a BGTaskScheduler request now; without run lists them
simrun store MyApp use Products.storekit    # the app sells its products, without dialogs (one built from an .xcodeproj sells those of its scheme by itself); then buy, refund, fail on | cancel (also of AppStore.sync). Per profile, also while it is closed; relaunch a running app after `use`
simrun icloud MyApp -p phone sign-in ada    # profiles signed in as one share NSUbiquitousKeyValueStore; the default is signed out
simrun addmedia MyApp cat.heic ann.vcf      # into the photo library and the contacts, which start empty
```

A link to Safari or another app puts the app in the background and opens nothing. `app.openedURLs()` lists such URLs, and
`(await app.waitForOpenedURL("https://example.com/**")).url` waits for one.

To test a change of `NSUbiquitousKeyValueStore` from another device, write it in a second profile. The first one, once it
has used the store, gets `didChangeExternallyNotification` with `NSUbiquitousKeyValueStoreServerChange` and the changed keys:

```bash
simrun run --detach MyApp.app; simrun run --detach -p other MyApp.app
simrun icloud MyApp -p default sign-in ada; simrun icloud MyApp -p other sign-in ada
simrun eval MyApp -p other "objc.send(objc.send('NSUbiquitousKeyValueStore', 'defaultStore'), 'setObject:forKey:', 'dark', 'theme')"
```

Permission alerts, banners, the Home Screen with widgets, Live Activities and the Lock Screen are iOS's own, not the app's.
To see and tap them, turn them on:

```bash
simrun set MyApp springboard=on                  # or run --set springboard=on; the first alert takes about 6 s
simrun privacy MyApp reset all                   # the app asks again
simrun eval MyApp "await springboard.getByRole('button', { name: 'Allow' }).tap()"   # springboard.snapshot() reads them
simrun background MyApp                          # the Home Screen, with a Live Activity in the island; lock: the Lock Screen
simrun eval MyApp "await springboard.getByRole('element', { name: 'MyApp' }).longPress();
  await springboard.getByRole('button', { name: 'Small widget' }).tap()"   # turns the icon into the widget
simrun set MyApp home-icons=tinted-dark home-tint=#FF9500 home-wallpaper=/tmp/beach.jpg   # how the Home Screen looks
```

`setAlternateIconName` changes the icon there, and with `springboard=on` returns only once "OK" is tapped in iOS's alert about
it. For pictures of all icons in all looks: `simrun capture --icons` ([look.md](look.md)).

A web page, in a `WKWebView`, Safari's screen or a web sign-in, is in the snapshot like the rest of the screen, and `getByRole`
finds, taps and fills what is on it. A `<select>` is a button that opens a menu with its options. `web.evaluate(…)` runs
JavaScript in the page.

Scripts that reach the page through `ios_webkit_debug_proxy`, such as Playwright's, work too. Give it
`-s unix:$(simrun webinspector MyApp)` instead of the simulator's `RWI_LISTEN_SOCKET`.

## Files, microphone, camera

- **File pickers** show as a blank sheet. After the tap that opens one, `simrun pick MyApp` says what it takes,
  `simrun pick MyApp /tmp/photo.jpg` answers it (a save picker takes a folder or a path), `--cancel` closes it.
  `run --pick <file or folder>` answers every one. A document app lists its Documents, and its Browse button is such a
  picker.
- **The share sheet** lists the app's activities, Copy and Save to Files (another such picker), but no other apps. Rows
  below the round buttons are behind View More.
- **Microphone and camera:** launch with `--mic speech.m4a` or `--camera qr.png`. With files, macOS asks the user for no
  permission. The audio plays from its start each time the app starts recording.

## Appearance, text size, orientation, language, time zone

`simrun set` switches in a running app what the Simulator's menus and `simctl ui` / `simctl status_bar` do:

```bash
simrun set MyApp appearance=dark text-size=accessibility3
simrun set MyApp orientation=landscape-left
simrun set MyApp locale=ar_EG                    # starts the app again in the same process: its state is gone
simrun set MyApp time-zone=Asia/Tokyo            # the app is told, as on a trip; its calendar notifications move with it
simrun set MyApp time=9:41 battery-level=100     # the status bar
simrun set MyApp keyboard=software               # the on-screen keyboard; tap its keys with getByRole("key", …)
simrun set MyApp appearance=default              # back; without pairs it prints what is set
```

- A wrong key lists them all: contrast, motion, bold text, `animations` ([look.md](look.md)), `voiceover=on` (the app takes VoiceOver for running), `layout-direction=rtl` and more.
- `run --set <key>=<value>` starts the app with one. The next launch has the defaults again, except when the user relaunches it in its window. They can also change all of this there: `simrun set MyApp` prints what is set now.
- The app turns only if it supports the orientation. If it doesn't, `set` prints "this app stays in portrait": that is the app, not a bug in SimRun. After turning, points are those of the turned screen.
