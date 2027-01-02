# What iOS does to an app

The system module (`shims/app/system/`) opens URLs in an app, suspends it, delivers its notifications and more. Each is an
operation with a name and a dictionary, registered with `SRSystemOn`. The commands and scripts (`system.openURL(…)`) perform the
same ones. How to use them is in `skyroom help` and the skill's [ios.md](../skills/skyroom/reference/ios.md).

## Which daemons run

A daemon of the runtime runs under simns when it works alone. Where it needs half of iOS, SkyRoom stands in for it. A stand-in
speaks the daemon's XPC protocol (`SRStandInFor` in `services.m`), so the frameworks above it are Apple's.

| | | Why |
|---|---|---|
| locationd | the runtime's | needs few answers of others, which `locationd.dylib` gives |
| storekitd | the runtime's, one per profile that tests purchases | needs an app's record (`storekitd.dylib`) and its XPC service |
| contactsd, assetsd | the runtime's | need only tccd's consent and the types of files |
| calaccessd, remindd | the runtime's, one of each per app container that uses EventKit | need tccd's answers, and would share their data between all apps and profiles |
| financed, StatusKitAgent | the runtime's, one of each per app container that uses them | as above. Wallet ends without the first, a conversation in Messages hangs without the second |
| sharingd | the runtime's | `sharingd.dylib` ends its endless search for other apps' extensions |
| SharingUIService, SafariViewService | their views, in the app | are apps that SpringBoard would host in the app's window |
| usernotificationsd | stand-in | keeps its records by those of LaunchServices and SpringBoard |
| runningboardd | stand-in | manages processes that launchd started |
| chronod | stand-in | finds widgets through LaunchServices and shows them in SpringBoard |
| syncdefaultsd | stand-in | syncs through CloudKit with an account |
| siriactionsd, linkd | stand-in | index App Intents through LaunchServices |
| dasd | stand-in | decides by the user's habits, the Simulator has no part of it |
| tccd | stand-in | identifies apps by LaunchServices and asks through SpringBoard |

With `springboard=on` the runtime's own usernotificationsd, runningboardd, chronod and tccd run beside SpringBoard
([springboard.md](springboard.md)).

## The Mac's identifiers

A Simulator process can read the identifiers of the Mac: in the Simulator MobileGestalt's `SerialNumber` is the Mac's. SkyRoom gives the app, its helpers and the daemons made-up ones, the same on every Mac (`shims/identity/`):

| | |
|---|---|
| serial numbers, also the main board's and the built-in display's | `SKYROOM000` |
| `IOPlatformUUID`, `gethostuuid`, the Thunderbolt domains | `00000000-0000-0000-0000-000000000002` |
| MAC and Bluetooth addresses, as iOS gives them | `02:00:00:00:00:00` |
| ECIDs and the other identifiers of chips, of the built-in display, of Thunderbolt ports and of connected Apple devices | `02` and zeros |

- All of them come from the Mac's IORegistry, whose functions are replaced there. MobileGestalt asks these too.
- A property is known by its name. The `identity` check looks for the Mac's values in all properties, so it finds them under
  another name.
- `getifaddrs` is left as it is: macOS 27 hides the addresses itself.
- An app that makes the system calls itself, or sends its own Mach messages to IOKit, still gets the Mac's. So does one that asks for
  the UUID of a volume, or for the UUID or EDID of a connected display, and one that reads them in the Mac's files.

## URLs

- A URL comes as SpringBoard sends it, in a scene action. In the background the URL comes first, then the foreground, as on iOS
  27.2. `sourceApplication` is nil.
- The `apple-app-site-association` file isn't read, so a link that a device would leave to Safari opens too.
- An app that opens Safari, Settings or another app of the system goes to the background. Everything else fails, as in the
  Simulator, `tel:` for one.

## The life of an app

- **Background:** when the app has no background task left, its process and its web views' are stopped with SIGSTOP. An app that
  doesn't end its task after 30 s is killed, as on a device. One with the `audio` background mode goes on while it or a page of it plays.
- Whatever needs the app resumes it first.
- **Lock:** `isProtectedDataAvailable` turns false. Files stay readable.
- **Quitting** runs `applicationWillTerminate`, but not in a suspended app.

## Notifications

- The records are SkyRoom's, in the app's container. A request whose time comes while the app is suspended or closed is delivered
  at the next launch.
- As on iOS, a request whose time has passed when it is added isn't kept, without an error. A calendar trigger without a time zone
  follows the app's. An hour that a change skips isn't delivered late.
- `push` delivers `content-available` as `didReceiveRemoteNotification`. `simctl push` refuses a payload that is only that.

## Permissions

- They are in the app's container, but for the location's, which is locationd's and the same in all profiles.
- EventKit's questions come to tccd from calaccessd, so the app itself asks first (`events.m`) and calaccessd is told the answer
  (`tccd.dylib`).
- remindd keeps its own settings with those of all apps, such as the default list chosen in Apple's Reminders.
- The camera and the microphone also need SkyRoom's own permission on the Mac.
- An app of the system has those of them that its entitlements say (`com.apple.private.tcc.allow`), without asking.

## Location

- locationd simulates it with `CLSimulationManager`, as for `simctl location`. It is one location for all apps, until SkyRoom
  quits. Before there is one an app gets `kCLErrorLocationUnknown`.
- locationd follows a route only for an app that already listens. One that starts later gets the end of the route.
- An app leaves its bundle's path in `Library/SkyRoom/Apps/<bundle ID>` of the device's data, and posts whether it is in front as
  the state of the notifyd name `com.tabonx.skyroom.app.<bundle ID>`.
- locationd looks up nanoregistryd and ids_simd as it starts, and hangs without them.

## Web sign-in and the share sheet

- `ASWebAuthenticationSession` and `SFSafariViewController`: the view service's class `SFBrowserServiceViewController` is loaded
  into the app in place of the remote one. The question whether the app may use a site to sign in is answered with yes.
- The share sheet is ShareSheet.framework in the app (`sharesheet.m`). Save to Files is an extension on iOS, here an activity with
  a [document picker](docpicker.md).

## Widgets

The app starts its widget extension as a child process with `widgets.dylib`, and ends it after each command. With `springboard=on`
the runtime's chronod does instead.

1. The executable starts at `NSExtensionMain`, which `app.dylib` takes to the program's own `@main` type.
2. `WidgetBundle.main()` registers the widgets and waits for a host in ExtensionFoundation's `bootstrap(with:)`. `widgets.dylib`
   takes its place, and asks the object WidgetKit would export to chronod.
3. WidgetKit writes each timeline as an archive of views. The library reads it with `WidgetArchiver`, as SpringBoard does, and
   draws the entries with `ImageRenderer`.

The private Swift API is declared in `WidgetKit.swiftinterface`, which the build adds to the SDK's. A configurable widget gets the
defaults of its intent. The extension has a container of its own (`Library/SkyRoom/Extensions/<bundle ID>`) and the app's groups
and keychain. On a clock of the app's it starts from the app's time and runs at the Mac's speed.

## App Intents

- They come from `Metadata.appintents`. LinkServices, which Shortcuts uses, performs them over its connection within a process,
  and says what a picker shows (`fetchOptionsForAction…`).
- A `@UnionValue` parameter has no such answer, so the default query of each of its entities is asked.
- With `isAppMetadataViaXPCEnabled` off, AppIntents reads the types from the app instead of asking linkd.
- An intent that asks to confirm is told yes. One that asks for a value fails and names the parameter.

## Background tasks

The Simulator refuses every request to `BGTaskScheduler`. Here one is kept until the app cancels it, ends, or `background-tasks
run` runs it, whatever its earliest date. An identifier that isn't in `BGTaskSchedulerPermittedIdentifiers` fails as on a device.

## Purchases

SkyRoom drives storekitd through the `SKTestSession` of the runtime's StoreKitTest.framework (`common/store.m`): in the app, or in
`simstore` when the app doesn't run.

- storekitd knows a client by the bundle around its program. So `simstore` runs as a copy in a bundle with the app's Info.plist.
- The file and transactions are in the profile's data container, for each runtime, so a saved state has them too. `off` keeps the
  transactions, `clear` forgets them.
- A launch of an app in DerivedData uses the StoreKit file that its project's scheme names at that moment (`SRCopySchemeStore`), or
  none. Of several schemes the one named like the app goes first. `use` and `off` have the last word in their profile, on that
  runtime. Schemes in a workspace aren't read, nor those of a project in a folder that SkyRoom needs access to
  ([macos.md](macos.md#data)).
- `use` and `off` end the profile's storekitd. A running app finds that when it next asks for products. On iOS 26 it can miss a
  purchase made outside it before that.
- StoreKit doesn't ask again after a failure, so an app that asked `AppTransaction.shared` before `use` has to be launched again.
- After a launch `Transaction.updates` first asks storekitd what is new, and would never tell of a purchase made meanwhile. So the
  first `skyroom store` waits until the app has asked, 10 s at most, 1 s for an app that never listened before.
- `AppTransaction.shared` has 1 January 1970 as `originalPurchaseDate` and the app's own version, as in Xcode.

## The key-value store of iCloud

`NSUbiquitousKeyValueStore` never reaches iCloud. The app needs the entitlement `com.apple.developer.ubiquity-kvstore-identifier`,
as in the Simulator. An account is a directory in `Library/SkyRoom/iCloud` of the shared data. A saved state has its name, not its
values. Signing in merges the values, the newer one of a key wins. Signing
out deletes them from the profile. The change reasons are those of the runtime's own syncdefaultsd:

| Reason | When |
|---|---|
| `…ServerChange` | another profile changed the keys |
| `…AccountChange` | the running app was signed in or out, without the keys |
| `…QuotaViolationChange` | the value didn't fit in 1 MB or 1024 keys, and wasn't saved |

## The app as LaunchServices knows it

- `Library/SkyRoom/Apps/<bundle id>` has the app's path, its data container and its vendor's identifier. `identifierForVendor` is
  the same for bundle identifiers that differ in the last component only.
- `UTType` and the functions before it, such as `UTTypeCreatePreferredIdentifierForTag`, get the declarations of the runtime's
  MobileCoreTypes.bundle and CoreTypes.bundle and of the app's Info.plist (`common/types.m`). An extension that nobody declares gives the same dynamic
  identifier as in the Simulator. A file's type is told by its extension.
- An app can switch to its alternate icons, as [springboard.md](springboard.md#the-apps-icon) says. SkyRoom's own list keeps the
  primary one.

## Tests

`python3 -m unittest discover -s tests/system`, after `make core test-apps`. The expected order of events is the Simulator's on
iOS 27.2, measured with the same app.

## Not supported

- Health. Unlike in the Simulator `isHealthDataAvailable` is NO, and requests and queries fail with
  `HKErrorHealthDataUnavailable`, in widgets too. The app's log says so once. A workout that is started anyway gets no answer.
- Notification service and content extensions, VoIP pushes, location triggers. The device token is made up.
- `startMonitoring(for:)` fails with `kCLErrorRegionMonitoringFailure`, for a reason not found yet. An app with the `location`
  background mode is suspended like any other.
- `skyroom widgets`: tinted and clear appearances, and controls. The sizes are those of the Human Interface Guidelines.
- App Intents: snippets, a choice between values, App Shortcuts' phrases, intents of an extension.
- `BGContinuedProcessingTask` and health research, refused as in the Simulator.
- The App Store's own sheets and a promoted purchase are untested. No dialog confirms a purchase.
- iCloud but the key-value store. `ubiquityIdentityToken` is nil.
- The system's pickers for photos and contacts, limited access to photos without SpringBoard, removing photos.
- Calendars and reminders of other apps: each app has only its own. Accounts, subscribed calendars, birthdays and alarms.
- EventKitUI's screens run in the app, so unlike on iOS they need the app to have the permission.
- Other apps in the share sheet, AirDrop and share extensions.
- An https callback of `ASWebAuthenticationSession` is untested.
