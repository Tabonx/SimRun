# system — what iOS does to an app

SpringBoard opens URLs in an app, moves it to the background, shows its notifications and asks for permissions. In
SimRun, app.dylib's system module (`src/sim/shims/app/system`) does it, on command:

```bash
simrun openurl MyApp 'myapp://item/42'          # or a universal link; launches an app that has exited
simrun background MyApp; simrun foreground MyApp; simrun lock MyApp; simrun unlock MyApp
simrun memory-warning MyApp
simrun push MyApp payload.json --tap            # - reads stdin
simrun notifications MyApp                      # scheduled and delivered; tap, deliver, clear
simrun privacy MyApp revoke notifications
simrun location MyApp set 50.0875,14.4213
simrun widgets MyApp -o widgets --family small  # draws them into widgets/<kind>-small-<entry>.png
simrun intent MyApp OrderCake size=large         # performs an App Intent; simrun intents lists them
simrun background-tasks MyApp run com.me.sync   # runs a BGTaskScheduler request; without run lists them
simrun store MyApp use Products.storekit        # tests purchases; then buy, refund, expire, fail on…
simrun icloud MyApp -p phone sign-in ada        # shares NSUbiquitousKeyValueStore with the others signed in as ada
simrun addmedia MyApp cat.heic clip.mov ann.vcf # into the photo library and the contacts
```

Each is an operation with a name and a dictionary of arguments. A file registers its own with `SRSystemOn`. The command
line, `simrun mcp` (its `system` tool) and scripts (`system.openURL(…)`, [scripting.md](scripting.md#the-api)) perform
the same ones. `SYSTEM_VERBOSE=1` logs them.

## Which daemons run

A daemon of the runtime runs under simns when it works alone. Where it needs half of iOS, SimRun stands in for it.

| | | Why |
|---|---|---|
| locationd | the runtime's | needs few answers of others, which `locationd.dylib` gives |
| storekitd | the runtime's, one for each profile that tests purchases ([simns.md](simns.md#a-containers-own-daemon)) | tests purchases by itself, given an app's record (`storekitd.dylib`) and its XPC service (`xpcservices.dylib`) |
| contactsd, assetsd (photos) | the runtime's | need only tccd's consent (`tccd.dylib`) and the types of files; iCloud, analysis and search stay away |
| usernotificationsd | stand-in | keeps its records by those of LaunchServices and SpringBoard, which don't run. The runtime's own draws the alert and the banners ([springboard.md](springboard.md)) |
| runningboardd | stand-in | manages processes that launchd started and describes; SimRun's are plain Mac processes. The runtime's own runs beside SpringBoard ([springboard.md](springboard.md)) |
| sharingd | the runtime's | fills in share sheets by itself. `sharingd.dylib` ends its endless search for other apps' extensions |
| SharingUIService (the share sheet) | its views, in the app | is an app that SpringBoard would host in the app's window |
| SafariViewService | its view controller, in the app | is an app that SpringBoard would host in the app's window |
| chronod | stand-in | finds widget extensions through LaunchServices, runs them with RunningBoard and shows them in SpringBoard. With `springboard=on` the runtime's own does ([springboard.md](springboard.md)) |
| syncdefaultsd (the key-value store) | stand-in | syncs through CloudKit with an iCloud account |
| siriactionsd and linkd (Shortcuts) | stand-in | index the App Intents of installed apps through LaunchServices |
| dasd | stand-in | decides by the user's habits and the device's power when a task runs; the Simulator has no part of it |
| tccd | stand-in (`tcc`, `shims/tccd`) | identifies apps by LaunchServices and asks through SpringBoard. The runtime's own puts the question ([springboard.md](springboard.md)) |

A stand-in speaks the daemon's XPC protocol: `SRStandInFor(name, accept)` in `services.m` takes the connections the
app makes to the service, so the frameworks above it are Apple's.

## URLs

`openurl` opens a scheme the app declares in `CFBundleURLTypes`, or an http(s) link to a domain of its
`com.apple.developer.associated-domains` entitlement. The `apple-app-site-association` file isn't read, so a link that a
device would leave to Safari opens too. The app gets the URL as SpringBoard sends it, in a scene action. Opened from the
background, the URL comes first, then the foreground, as on iOS 27.2. `sourceApplication` is nil.

An app that opens its own scheme gets the URL back. One that it opens in Safari, Settings or another app of the system
puts it in the background. Everything else fails, as in the Simulator: `tel:` for one.

A script reads the URLs an app has opened with `app.openedURLs()`, and waits for one with `app.waitForOpenedURL()`. Each is
`{ url, opened }`, where `opened` says whether anything took it. The log has them too.

An app that has exited is launched with the arguments, profile and device it last had, and finds the URL in its scene's
connection options.

## The life of an app

- **Background.** The scene goes to the background. When the app has no background task left, it is suspended:
  its process and its web views' are stopped with SIGSTOP, and `simrun list` says so. Background tasks end after 30 s
  (`SYSTEM_BACKGROUND_SECONDS`); an app that doesn't end its task when told is killed, as on a device.
- **Coming back.** Whatever needs the app (a script, a URL, a push, its window) resumes it first.
- **Lock.** Background, and `isProtectedDataAvailable` turns false with its notifications. Files stay readable.
- **Quitting.** SimRun asks the app to terminate, and `applicationWillTerminate` runs. A suspended app is killed without
  being told, as on a device.

## Notifications

`UNUserNotificationCenter` works with its own framework: permission, categories, settings, scheduled requests with time
and calendar triggers, badges, `willPresent` and `didReceive`. The stand-in keeps requests in the app's container, and
delivers one whose time comes while the app is suspended or not running at the next launch. As on iOS, a request whose
time has already passed when it is added isn't kept, and the app gets no error. One that repeats stays, without a time.
A calendar trigger without a time zone of its own follows the app's when `simrun set time-zone=…` changes it. An hour the
change skips isn't delivered late.

`simrun push` delivers a payload as APNs would: an alert is a notification, `content-available` calls
`didReceiveRemoteNotification`. The Simulator's `simctl push` refuses a payload that is only that. The top-level key
`Simulator Target Bundle` isn't needed.

A banner is drawn with `springboard=on` ([springboard.md](springboard.md)). `simrun notifications` lists what has arrived, `tap` opens one as a user would, with `--action` and
`--text` for its buttons, and `deliver` has a scheduled one arrive now. What the app in front doesn't have shown can't be
tapped.

## Permissions

An app that asks is allowed at once, as if the user tapped Allow. With `springboard=on` iOS's own alert asks
([springboard.md](springboard.md)). `simrun privacy MyApp revoke <service>` makes it
denied, `reset` lets it ask again, and `reset all` does so for every service, also those without a name here. Services: `notifications`, `camera`, `microphone`, `location`, `location-always`,
`contacts`, `photos`, `photos-add`.
The camera and the microphone also need SimRun's own permission on the Mac: until macOS has asked for it, they are
`not asked` even when granted.

They are kept in the app's container, but for the location's, which is locationd's and so the same in all profiles.

## Location

The runtime's own locationd runs, and simulates the location as for `simctl location`, with `CLSimulationManager`.

- `set` is a place, `start` a route that locationd fills in with a fix each second at `--speed`. It does so only for an
  app that already listens: one that starts later gets the end of the route.
- It is one location for all apps, and lasts until SimRun quits. Before there is one, an app gets
  `kCLErrorLocationUnknown`.
- `locationd.dylib` (`src/sim/shims/locationd`), inserted into it, answers what LaunchServices, runningboardd and
  SpringBoard would. An app leaves its bundle's path in `Library/SimRun/Apps/<bundle ID>` of the device's data, and
  posts whether it is in front as the state of the notifyd name `dev.simrun.app.<bundle ID>`.
- locationd's startup looks up nanoregistryd and ids_simd, and hangs without them (`SIMNS_DAEMONS`).

## Signing in on the web

`ASWebAuthenticationSession` and `SFSafariViewController` show their page in the app: the view service's class
`SFBrowserServiceViewController` is loaded into the app's process in place of the remote one, and WebKit does the rest
([webkit.md](webkit.md)). The question whether the app may use a site to sign in is answered with yes. Private sessions
keep their cookies to themselves. Scripts drive the page with `web` ([scripting.md](scripting.md#the-api)).

## The share sheet

`UIActivityViewController` and `ShareLink` show Apple's sheet, drawn by ShareSheet.framework in the app (`sharesheet.m`).
The runtime's sharingd says what it lists: the app's own activities, and the system's that run in the app. Save to Files is
an extension on iOS. Here it is an activity that exports text, pictures, data and files with a
[document picker](docpicker.md), so `simrun pick` answers it.

Other apps aren't there: no Safari, Reminders, AirDrop or share extensions. The first sheet takes 2.5 s, since sharingd
starts for it.

## Widgets

`simrun widgets` lists the app's widgets. With `-o` it draws their timelines into images, a PNG for each entry, and says
from when each is shown. `--dark` draws them for the dark appearance; else they look as the app does.

The app starts its widget extension as a child process, with `widgets.dylib` (`src/sim/shims/widgets`) in it, and ends
it after each command. A crash of the extension is reported and doesn't touch the app.

1. The executable starts at `NSExtensionMain`, which `app.dylib` takes to the program's own `@main` type instead.
2. `WidgetBundle.main()` registers the widgets and waits for a host in ExtensionFoundation's `bootstrap(with:)`.
   `widgets.dylib` takes its place, and asks the object WidgetKit would export to chronod.
3. WidgetKit writes each timeline as an archive of views. The dylib reads it back with `WidgetArchiver`, as SpringBoard
   does, and draws the entries with `ImageRenderer`.

A widget that the user configures gets the defaults of its intent, here and on the Home Screen. An App Intent is looked up in
the extension's `Metadata.appintents`, since Shortcuts' daemon, which WidgetKit would ask, doesn't run. The extension has a
data container of its own (`Library/SimRun/Extensions/<bundle ID>` in the app's) and shares the app's groups and keychain. If
the app has a [clock](determinism.md) of its own, the extension's starts from the app's time and runs at the Mac's speed. The
private Swift API is declared in `WidgetKit.swiftinterface`, which the build adds
to the SDK's.

## App Intents

`simrun intents` lists the App Intents of the app and their parameters. `simrun intent` performs one as Shortcuts would
and prints what it returns and says. An intent with `openAppWhenRun` brings the app to the foreground first.

```bash
simrun intent MyApp FindCakes 'layers=[1, 2]'            # {"value":[{"id":"sponge","layers":1,"type":"Cake"}]}
simrun intent MyApp OrderCake cake=sponge due=2026-01-02T10:00:00Z
```

An entity is given by its id, or by a text that finds only it. The app's query looks for the text, as in the picker of
Shortcuts. If the query has no search, the text has to be in the title of an entity that the picker shows. When none or several match,
the command fails and lists them with their ids. An entity in the result has a `display`: the title and subtitle the system shows.

```bash
simrun intent MyApp DecorateCake --options baker         # what the parameter's picker shows
simrun intent MyApp DecorateCake --options baker=Ada     # what it finds for a text
```

An intent that asks to confirm is told yes. One that asks for a value fails, and the error names the parameter.

The intents come from the app's `Metadata.appintents`. LinkServices, which Shortcuts uses, performs them over its
connection within a process. The same connection answers what a picker shows
(`fetchOptionsForAction…`). A `@UnionValue` parameter has no such answer, so the default query of each of its entities is asked.
AppIntents would ask linkd which types the app has. With `isAppMetadataViaXPCEnabled` off it
reads them from the app.

## Background tasks

The Simulator refuses every request to `BGTaskScheduler`. In SimRun a refresh or processing request is kept until the app
cancels it or `simrun background-tasks MyApp run <id>` runs it, whatever its earliest date. The command waits for the
app to complete the task and says how it did. After 30 s, or `--expire-after`, the expiration handler is called.

A request for an identifier that isn't in `BGTaskSchedulerPermittedIdentifiers` fails as on a device. Requests don't
outlive the app.

## Purchases

`simrun store MyApp use Products.storekit` has the app sell what a StoreKit configuration file of Xcode says. Products,
purchases, entitlements and the signed transactions are then those of StoreKit testing in Xcode. Running `use` again reads
a changed file.

Each [profile](architecture.md#data-containers) has its own file and transactions, for each iOS runtime. They are in its
data container, so a saved state has them too. `clear` forgets the transactions. `off` keeps them for the next `use`.

The app needn't run. Its profile must have run once.

```bash
simrun store MyApp                              # its products and transactions
simrun store MyApp buy com.me.pro               # outside the app, which gets it in Transaction.updates
simrun store MyApp refund com.me.pro            # its last transaction, or one by its id
simrun store MyApp expire com.me.monthly        # a subscription; renew renews it before its time
simrun store MyApp ask-to-buy on                # purchases wait for approve or decline
simrun store MyApp fail on                      # purchases and AppStore.sync() fail, until off
simrun store MyApp fail cancel                  # the customer cancels both
```

`use` and `off` end the profile's storekitd, so an app that already runs finds the change when it next asks for its
products, and on iOS 26 can miss a purchase made outside it before that. Launch it again after `use`. It notices an
expired subscription within half a minute.

After a launch, `Transaction.updates` first asks storekitd what is new, and would never tell of a purchase made meanwhile.
So the first `simrun store` waits until the app has asked, 10 s at most. It waits only 1 s for an app that never listened
before, or that starts on a manual clock at the date of its last launch. If the app starts to listen only
some time after such a launch, it waits the whole 10 s.

`AppTransaction.shared` is what it is in Xcode: `originalPurchaseDate` is 1 January 1970, and `originalAppVersion` the
app's own CFBundleVersion. StoreKit doesn't ask again after a failure, so an app that asked before `use` has to be
launched again.

No dialog asks to confirm a purchase in the app: it is bought at once. SimRun drives storekitd through the
`SKTestSession` of the runtime's StoreKitTest.framework (`src/sim/common/store.m`): in the app, or in `simstore`, a program
of its own, when the app doesn't run. storekitd knows a client by the bundle around its program, so `simstore` runs as a
copy in a bundle with the app's Info.plist. Without a file, the App Store has no account and sells nothing.

## The key-value store of iCloud

`NSUbiquitousKeyValueStore` works without iCloud and never reaches it. The app needs the entitlement
`com.apple.developer.ubiquity-kvstore-identifier`, as in the Simulator.

A profile starts signed out. It keeps its values to itself, as the Simulator does without an iCloud account. Profiles signed
in to the same account act as devices of one user:

```bash
simrun icloud MyApp -p phone sign-in ada        # any name; the app needn't run
simrun icloud MyApp -p pad sign-in ada
simrun icloud MyApp -p pad sign-out
simrun icloud MyApp -p phone                    # signed in as ada
```

What one saves, the others have at once. They hear of it in `didChangeExternallyNotification`, a closed app when it next
runs. The reasons are those of the runtime's own syncdefaultsd:

| Reason | When |
|---|---|
| `NSUbiquitousKeyValueStoreServerChange` | another profile changed the keys |
| `NSUbiquitousKeyValueStoreAccountChange` | the running app was signed in or out, without the keys |
| `NSUbiquitousKeyValueStoreQuotaViolationChange` | the value didn't fit in 1 MB or 1024 keys, and wasn't saved |

Signing in adds the profile's values to the account's, and the newer one of a key wins. Signing out deletes them from the
profile. An account is a directory in `Library/SimRun/iCloud` of the shared data. A saved state has the account's name but
not its values. The iPhone and the watch have accounts of their own.

## The app as LaunchServices knows it

The runtime's lsd doesn't run. The app leaves its path, its data container and its vendor's identifier in
`Library/SimRun/Apps/<bundle id>`, where the daemons' libraries find it. `UIDevice.identifierForVendor` is that
identifier: the same for apps whose bundle identifiers differ in the last component only.

Without it `UTType` knows only the names of the system's types. SimRun reads their declarations from the runtime's
MobileCoreTypes.bundle and the app's Info.plist (`src/sim/common/types.m`). A file's type is told by its extension.

An app can switch to its alternate icons, with the Simulator's errors for a name it doesn't have. The choice stays in the
app's container. iOS's alert about the new icon doesn't come up.

## Photos and contacts

All apps of a device share one photo library and one address book, empty at first. An app that asks for them is allowed,
unless `simrun privacy` revoked `contacts`, `photos` or `photos-add`. `simrun addmedia` adds images, videos and vCards
through a running app, whether or not that app has the permission.

## Tests

`python3 -m unittest discover -s tests/system`, after `make core test-apps`. SystemTest (SwiftUI) and SystemUIKit print
a line for each thing that happens to them. `SIMRUN_TEST_RUNTIME=23F73` runs them on iOS 26.5. The expected order of
events and values are the Simulator's on iOS 27.2, measured with the same app; 27.3 has the same.

## Not supported

- An alternate icon the app has switched to: SimRun's own list and the app's window keep the primary one.
- Notification service and content extensions, VoIP pushes, location triggers. The device
  token is made up.
- `CLLocationManager.startMonitoring(for:)` fails with `kCLErrorRegionMonitoringFailure`, for a reason not found yet.
- An app with the `location` background mode is suspended in the background like any other.
- Resetting an app's data leaves its location permission: `simrun privacy MyApp reset location`.
- `simrun widgets`: tinted and clear appearances, and controls. The sizes are those of the Human Interface Guidelines for
  the screen's width. Widgets on the Home Screen and Live Activities need `springboard=on` ([springboard.md](springboard.md)).
- App Intents: snippets, a choice between values, App Shortcuts' phrases, and intents of an extension.
- Background tasks: continued processing (`BGContinuedProcessingTask`) and health research, refused as in the Simulator.
- Purchases: the App Store's own sheets (offer codes, managing subscriptions, refund requests) are untested, as is
  a promoted purchase.
- iCloud: everything but the key-value store. `FileManager.ubiquityIdentityToken` is nil, also when signed in.
- Photos and contacts: the system's pickers (`PHPickerViewController`, `PhotosPicker`, `CNContactPickerViewController`),
  limited access to photos, removing photos (iOS asks the user), albums the analysis makes.
- The share sheet's header shows no icon of an app, where iOS has one for a picture, and no picture of a web page.
- Opening an https callback of `ASWebAuthenticationSession` is untested.
