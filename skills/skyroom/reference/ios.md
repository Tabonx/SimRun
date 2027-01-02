# What iOS does to an app

Links, push, permissions, location, widgets, purchases, files, camera, appearance, language.

```bash
skyroom openurl MyApp 'myapp://item/42'      # also universal links; launches an app that has exited
skyroom background MyApp                     # suspends it; foreground, lock, unlock, memory-warning
echo '{"aps":{"alert":"Hi"}}' | skyroom push MyApp - --tap
skyroom notifications MyApp                  # what is scheduled and has arrived; banners need springboard=on
skyroom privacy MyApp revoke camera          # apps that ask are allowed, unless revoked
skyroom location MyApp set 50.0875,14.4213   # for all apps; start <place> <place>… moves along a route
skyroom widgets MyApp -o widgets --family small   # draws its widgets' timelines into PNGs; without -o lists them
skyroom intent MyApp OrderCake cake=Opera    # performs an App Intent, prints its result; skyroom intents lists them
skyroom intent MyApp OrderCake --options cake   # the entities to choose from, with their ids; cake=op searches
skyroom background-tasks MyApp run com.me.sync   # runs a BGTaskScheduler request now; without run lists them
skyroom store MyApp use Products.storekit    # the app sells its products, without dialogs (one built from an .xcodeproj sells those of its scheme by itself, but not if the project is in Documents or another guarded folder that SkyRoom has no access to); then buy, refund, fail on | cancel (also of AppStore.sync). Per profile, also while it is closed; relaunch a running app after `use`
skyroom icloud MyApp -p phone sign-in ada    # profiles signed in as one share NSUbiquitousKeyValueStore; the default is signed out
skyroom addmedia MyApp cat.heic ann.vcf      # into the photo library and the contacts, which start empty
```

A link to Safari or another app puts the app in the background and opens nothing. `app.openedURLs()` lists such URLs, and
`(await app.waitForOpenedURL("https://example.com/**")).url` waits for one.

To test a change of `NSUbiquitousKeyValueStore` from another device, write it in a second profile. The first one, once it
has used the store, gets `didChangeExternallyNotification` with `NSUbiquitousKeyValueStoreServerChange` and the changed keys:

```bash
skyroom run --detach MyApp.app; skyroom run --detach -p other MyApp.app
skyroom icloud MyApp -p default sign-in ada; skyroom icloud MyApp -p other sign-in ada
skyroom eval MyApp -p other "objc.send(objc.send('NSUbiquitousKeyValueStore', 'defaultStore'), 'setObject:forKey:', 'dark', 'theme')"
```

Permission alerts, banners, the Home Screen with widgets, Live Activities and the Lock Screen are iOS's own, not the app's.
To see and tap them, turn them on:

```bash
skyroom set MyApp springboard=on                  # or run --set springboard=on; the first alert takes about 6 s
skyroom privacy MyApp reset all                   # the app asks again
skyroom eval MyApp "await springboard.getByRole('button', { name: 'Allow', exact: true }).tap()"   # springboard.snapshot() reads them
skyroom background MyApp                          # the Home Screen, with a Live Activity in the island; lock: the Lock Screen
skyroom eval MyApp "await springboard.getByRole('element', { name: 'MyApp' }).longPress();
  await springboard.getByRole('button', { name: 'Small widget' }).tap()"   # turns the icon into the widget
skyroom set MyApp home-icons=tinted-dark home-tint=#FF9500 home-wallpaper=/tmp/beach.jpg   # how the Home Screen looks
```

`setAlternateIconName` changes the icon there, and with `springboard=on` returns only once "OK" is tapped in iOS's alert about
it. For pictures of all icons in all looks: `skyroom capture --icons` ([look.md](look.md)).

A web page, in a `WKWebView`, Safari's screen or a web sign-in, is in the snapshot like the rest of the screen, and `getByRole`
finds, taps and fills what is on it. A `<select>` is a `combobox`, which opens a menu with its options as buttons. `web.evaluate(…)` runs
JavaScript in the page. Of taps in a row a page can lose some clicks without an error: after each tap, wait with `expect` for what it changes.

Scripts that reach the page through `ios_webkit_debug_proxy`, such as Playwright's, work too. Give it
`-s unix:$(skyroom webinspector MyApp)` instead of the simulator's `RWI_LISTEN_SOCKET`.

## Files, microphone, camera

- **File pickers** show as a blank sheet. After the tap that opens one, `skyroom pick MyApp` says what it takes,
  `skyroom pick MyApp /tmp/photo.jpg` answers it (a save picker takes a folder or a path), `--cancel` closes it.
  `run --pick <file or folder>` answers every one. A document app lists its Documents, and its Browse button is such a
  picker.
- **The share sheet** lists the app's activities, Copy and Save to Files (another such picker), but no other apps. Rows
  below the round buttons are behind View More.
- **Microphone and camera:** launch with `--mic speech.m4a` or `--camera qr.png`. With files, macOS asks the user for no
  permission. The audio plays from its start each time the app starts recording.

## Appearance, text size, orientation, language, time zone

`skyroom set` switches in a running app what the Simulator's menus and `simctl ui` / `simctl status_bar` do:

```bash
skyroom set MyApp appearance=dark text-size=accessibility3
skyroom set MyApp orientation=landscape-left
skyroom set MyApp posture=partially-open          # folds and unfolds an iPhone Duo: closed, partially-open or open
skyroom set MyApp locale=ar_EG                    # starts the app again in the same process: its state is gone
skyroom set MyApp time-zone=Asia/Tokyo            # the app is told, as on a trip; its calendar notifications move with it
skyroom set MyApp time=9:41 battery-level=100     # the status bar
skyroom set MyApp keyboard=software               # the on-screen keyboard; tap its keys with getByRole("key", …)
skyroom set MyApp appearance=default              # back; without pairs it prints what is set
```

- A wrong key lists them all: contrast, motion, bold text, `animations` ([look.md](look.md)), `voiceover=on` (the app takes VoiceOver for running), `layout-direction=rtl` and more.
- `run --set <key>=<value>` starts the app with one. The next launch has the defaults again, except when the user relaunches it in its window. They can also change all of this there: `skyroom set MyApp` prints what is set now.
- The app turns only if it supports the orientation. If it doesn't, `set` prints "this app stays in portrait": that is the app, not a bug in SkyRoom. After turning, points are those of the turned screen.
- An iPhone Duo (`run -d "iPhone Duo"`) is closed at launch. Opened, the app moves to the inner screen: `app.screen()`, points and pictures are those of the screen in use. At `partially-open` the app gets a hinge angle of 130° (134° in the Simulator) and the fold as a division. The angle jumps there without the degrees between. `skyroom capture --set posture=closed,partially-open,open` takes all three. A film keeps the size of its first picture, and the other screen is scaled into it.
