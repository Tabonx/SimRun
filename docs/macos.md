# macOS apps

`skyroom run --detach --headless MyApp.app` runs a macOS app that nobody sees and that has data of its own. `skyroom help run` says
which commands work with it. It needs no iOS runtime. The server's side is `server/mac.m`, what is inserted into the app `src/mac`.

SkyRoom would rather not run an app than show it. If its library isn't loaded, or can't hide a window or connect, the app ends
or has no windows at all.

## The copy

Each run gets a copy of the app in the user's temporary folder, signed ad hoc without the hardened runtime, or dyld would insert
nothing.

- macOS checks each new file with code as it is first run, which takes longer than to copy and sign a small app. So the server keeps the
  copy when a run has ended, and the next run takes it if no file of the app or of the copy has changed since, by inode and `ctime`.
  Otherwise it is made again, so a relaunch always runs what was built last. A server that ends deletes its copies. One where a program of
  the app still has the lock goes when the folder is used again, or as the next server starts.
- macOS kills an ad hoc signed app at its start if it has an entitlement that takes a provisioning profile
  (`com.apple.developer.*`, `keychain-access-groups`). So the copy has no entitlements. Whoever asks in the app's process gets those
  of the original: `entitlements.m` answers for the kernel (`csops`), which `SecTask` and XPC ask, and in `SecCode`. A program that
  the app starts gets none, except for an exit test. Services of macOS see the copy, so an entitlement opens none of them. The
  signature itself doesn't pass as Apple's or the developer's.
- Extensions and XPC services of the app are left out. launchd would start them outside of SkyRoom's sandbox, and those would see
  the user's data.
- Not run: Mac Catalyst, Intel only, arm64e, and an executable with a `__RESTRICT` segment.
- The copies lie in folders with numbers that are used again. macOS keeps a record of each path an app has ever started from, also once
  nothing is there. `tccd`, which the WindowServer asks several times about an app that starts, reads all records with the app's name.
- macOS may empty the temporary folder of files unused for three days, also under an app that runs that long.

## Windows

A window goes into a space that is on no display before the app can order it in. There it is drawn, can be key, and never
appears.

- The window server itself moves some windows to the space in front, also a full screen one, as they are ordered in: those that AppKit's
  `moveToActiveSpace` is set for, and those without a space, such as a sheet that was ordered out. So the transaction that orders a
  window in also puts it back.
- The window server puts a window that comes to the front below the last one that did in the app the user is in, for as long as that one
  is there. A window of the hidden app that is above both would stay in front. So `hide.m` orders it without that condition.
- The window server tells AppKit which windows can be seen (`occlusionState`), but of none in the hidden space. WebKit and MapKit would stop
  there, and a few seconds later the window server would have nothing left of a page or a map. So `hide.m` tells AppKit that each open window can be seen.
- `SLSCopySpacesForWindows` names only spaces of displays. Whether a window is in the hidden one, only
  `SLSCopyWindowsWithOptionsAndTags` tells.
- The Dock makes a window full screen. It puts it into a new space on the display, whatever the app itself may do, so the sandbox
  keeps the app from the Dock.
- A sandbox can't take the window server away from a process and give it back. So the app needs a sandbox extension to look it up,
  which the library uses once and releases. A program started by the app would inherit it otherwise, also one of Apple's, into
  which dyld inserts nothing.
- Services of macOS draw for an app: file panels, the dialogs of a password and of Touch ID, permissions, notifications. They run as
  the user, and the open panel's also writes the app's preferences into the user's. So the app reaches only the services listed in
  `isolateMacApp`, which do none of that. The library puts a file panel of its own in their
  place ([docpicker.md](docpicker.md#macos-apps)), the others answer with an error.
- Every app on the Mac hears a distributed notification. AppKit posts some for each menu, beep and change of appearance, so the app
  reaches no `distnoted`: it neither sends nor hears any, not even its own. The sandbox's `distributed-notification-post` would let
  those without `userInfo` through.
- A Darwin notification (`notify.h`) is heard by every process that listens for its name, such as the widgets of an installed copy of the
  app. The sandbox's `darwin-notification-post` stops none in practice. `notify.m` adds the profile's folder to the app's names, so the app
  and the helpers in its bundle hear each other and nobody else. macOS's own names, such as those of preferences and Core Data, stay,
  but for loginwindow's (`com.apple.sessionagent.`): an app that hears that the Mac is locked gives accessibility clients, such as XCTest,
  the application in place of each window.

## Looking at the app

Scripts have the elements from `ax.m` and `menus.m`, the pictures come from `picture.m`. Both work while the Mac is locked and its displays sleep.

- **Coordinates:** frames, tap points, clips and pictures begin at the upper left corner of the rectangle around all visible windows,
  which is also `app.screen()`. It moves when a window opens further left or up.
- **Elements:** the library asks the app's objects as AppKit does when another process wants to know.
- **Waking SwiftUI:** SwiftUI makes its elements once an accessibility client has asked AppKit for anything, and leaves names out of
  windows that were there before. The library asks for one attribute before the first window. Pictures, first responder and number of
  layers of MacTest's screens are the same with and without it.
- **Rows:** AppKit makes the element of a row, a segment or a column header anew for each look. So they are kept until the next look at
  their window, and one with the same role, name and ID takes over the ref.
  A list that is filtered or scrolled can show another row with the same elements, so in a list a ref also belongs to its row.
  In an `NSOutlineView`, which the lists and tables of SwiftUI are, a row is its item. An `NSTableView` only knows numbers, so a row is its
  number and the view that shows it, and has new refs after `reloadData`. In an old table of cells it is its number and its texts.
  An `NSCollectionView` uses its views again, and each time it asks for one that is another row. In a list of which none of that is known, such
  as an `NSBrowser`, what AppKit makes anew has other refs at each look.
- **Pictures:** `SLSHWCaptureWindowListInRect` gives what the window server has composed, Liquid Glass included, without the shadows of windows but an alert's.
  Gray is what no window covers. If there is no picture, an error says why. The app's main thread isn't needed.
  The picture has all of a window that reaches over the edge of the display. While no window reaches onto one, some Macs still
  give a picture and others an error, and a film has no new picture from that time.
- **Films:** macOS's recording APIs need a permission and show that they record. So the server asks the app up to 60 times a second for what the
  window server has composed (`SR_MSG_WINDOWS`), and gets the `IOSurface` itself. The app draws nothing for it, which costs it about 2 % of a core.
  A film has one size, its windows don't: when they no longer fit, `recorder.m` begins a new part with more room, and joins the parts in the end.
  The encoder takes no more than some 35 million pixels, the room for the next part included. So a film leaves out the windows that are on
  no display. When the others need more, it has only what the displays show, and warns if that leaves something out.
- **Idle:** the app is idle once `commitId` of its `CAContext`s stands still and no layer has a running animation. The blinking text
  cursor doesn't count. A web page that keeps moving keeps the app busy, as an animation of its own does.
  Windows open and close without their animation, for the library turns off the default `NSAutomaticWindowAnimationsEnabled`.
- **Appearance:** `_HIMenuBarSetAppearanceOverride` is HIToolbox's own switch for one process. AppKit asks HIToolbox for the appearance of the
  Mac, so nothing in the app is set. The library tells the app of a change, as the notification for it doesn't come.
  The default `AppleInterfaceStyle` stays the user's.
- **Sleeping displays:** they stop every `CADisplayLink`, and AppKit's and SwiftUI's animations would never end. `ticks.m` runs such
  links by a timer. Metal, SceneKit, RealityKit, SpriteKit and maps draw by a `CVDisplayLink`, which runs on, but is made for the active
  displays. While there are none, the app gets those that are connected.
- **`CAMetalDisplayLink`** stops after three frames, whether the displays sleep or not: its layer gets no further drawable.
- **Windows on screen:** AppKit asks the window server which windows are on a display, for "Close All" too, and gets those of the hidden
  space.
- **Hidden and minimized:** an app that hides itself has no windows for a script. The Dock would minimize a window, and the app can't
  reach it, so `miniaturize:` does nothing, and a script that asks for it gets an error.
- **Items of the menu bar** (`NSStatusItem`, `MenuBarExtra`) are drawn by Control Center and have no window. The library turns off the
  default `NSStatusItemUseControlCenter`, so each has one, in the hidden space and transparent. `status.m` lays them out where the menu
  bar is, so that menus and popovers open below them. Control Center would also open the window of a `MenuBarExtra`: the library does.
- **Layers and fonts:** [inspect.md](inspect.md).
- **Web pages** are asked as in iOS apps ([scripting.md](scripting.md)). The library gets the place of an element in the page and works out that on the
  screen from the web view's zoom, magnification and insets. What lies at the edge where the page has its scroller counts as covered, for the
  scroller takes the click also while it is hidden. A page that doesn't answer within a second keeps the elements that it had, and the
  snapshot says so.
- **Not read:** what a view draws without telling accessibility.

## Clicks and keys

`input.m` posts events into the app's own queue. The window server learns nothing of them, so the pointer stays where it is, and
what AppKit would ask it (the pressed buttons, the modifiers, the pointer's place) has the script's answer.

- **Right click:** AppKit's own `mouseEventWithType:` gives it button number 0, and SwiftUI takes it for a left click. The library sets
  the number.
- **Moves and scrolling:** the window server reports only that the pointer comes into a window or leaves it, as an event with the number of
  the window's region, and AppKit finds the tracking areas in it. A scroll event needs its window and the place in it besides the one on
  the display.
- **Tooltips:** AppKit asks the window server which window is under the pointer, and gets the answer from `input.m`. The place of a tooltip
  becomes a tracking area only when it is shown, and counts from the next move. So the pointer moves by a point before it leaves.
- **A window taken by its title bar** is moved by the window server, and the app gets no event of it. So `input.m` asks the window server
  for the region that it is taken by, and moves it itself. An app's own `performDrag(with:)` comes to the same.
- **Drag and drop** works inside the app. CoreDrag would follow the user's pointer, draw what is dragged and ask whatever app is under it, so
  it never starts. `drag.m` gives AppKit's handlers for the app's windows the messages that CoreDrag has for them, and answers where the
  pointer is and that the drag is the app's own. Its pasteboard is one of the app's. Nothing is drawn of what is dragged. Let go outside of
  the app's windows, or begun with the old `dragImage:at:` that waits for the end, a drag fails.
- **Keyboard:** AppKit matches the shortcuts of menus against the user's keyboard, on which "1" may need shift. So the app is told that
  it is a US one, and a menu gets its shortcut from `menus.m`: AppKit itself doesn't match shift with a digit.
- **Shortcuts for wherever the user is** (`RegisterEventHotKey`) stay in the app, and macOS doesn't hear of them. `shortcuts.m` keeps what the
  app has registered, and a script that presses one sends the app the Carbon events of macOS, before a menu could take the key. An open
  menu gets all keys, and no shortcut. `addGlobalMonitorForEvents` gets nothing, as no other app's keys reach the app.
- **Text** stays as the script has it: AppKit's automatic quotes, dashes, corrections and capitals are off by default.
- **Menus:** an item is performed without opening the menu. Whoever looks into a closed one has its delegate fill it, open it and close it, as
  AppKit would, but for the Services menu, which lists what other apps on the Mac offer. For a key a menu is filled too but
  doesn't open, as in AppKit, unless its delegate has `menuHasKeyEquivalent:forEvent:target:action:`.
  An open menu runs its own event loop. Scripts go on in it, for they run in the common modes. AppKit would close it when the user goes to
  another app, and isn't told of that.
- **Windows:** one behind another comes to the front before a click. If another window is still at the point, the click fails.
- **What nothing took:** a key, a click, a drag or the wheel that goes through all responders to `noResponderFor:`, a key that a text view
  drops, a drop that nothing takes, and a call that `leave.m` refuses are an error of the action. A click on a text or an image that
  nothing took is only a warning. If something drawn over a button takes the click itself, the script isn't told: SwiftUI draws both in
  one view. Nor is it told of a key that a web page has no use for: WebKit hands that back whether the page listens to it or not.

## The rest of the Mac

- The app can't take a display, move the pointer, press keys in other apps, register a shortcut for all apps, read the screen, hide
  other apps or end them. `leave.m` has the calls that do nothing instead.
- What the user types and clicks goes to their app alone. AppKit takes the keyboard of the whole Mac for as long as a menu is open
  (`CPSStealKeyFocusReturningID`), also in an app that isn't in front, and has the window server send it the clicks into other apps
  (`CGSSetBackgroundEventMask`), then and for `addGlobalMonitorForEvents`. Neither happens here, and a menu works without. None of the
  user's keys and buttons is down for the app when it asks.
- A script's click isn't the user's. AppKit tells the window server of each left one with `SLSDoDeferredOrdering`, which would end the user's
  drag of a window and could bring the app to the front. So it does nothing, and `input.m` itself orders the clicked window to the front, if it
  can become key.
- The app can't bring another one to the front, nor change the cursor.
- The sandbox keeps the app from the drivers of all input devices, also a gamepad or a security key, and from the services that
  do the same for it: `iohideventsystem` changes Caps Lock and the key repeat, `hiservices-xpcservice` changes Caps Lock and shows a file
  in Finder. So double clicks and the key repeat have the times of a new Mac, not the user's.
- The trackpad doesn't click under the user's finger for `NSHapticFeedbackManager`.
- The app has no sound and no microphone. `coreaudiod` would ask the user for the microphone in the name of SkyRoom as soon as an app
  opens an input, so the sandbox keeps the app from it. Playing fails as on a Mac without a sound device. In web views media stays
  paused and there is no `navigator.mediaDevices`: a page that plays becomes the one that the media keys control, also a muted one.
- WebKit puts a page to sleep if it can't have the assertions of `runningboardd`. That one also launches apps, so the app is only told
  that it has them.

## Data

- `NSHomeDirectory()` follows `CFFIXED_USER_HOME`, preferences and the temporary folder don't. They follow `getpwuid` and `confstr`.
- `cfprefsd` would keep the preferences in the user's home. Without it CoreFoundation writes the files itself, but only seconds
  after a change, and loses the change if the app has ended by then. The library writes at once.
- The data is in `data/Containers/Data/Mac`, apart from that of an iOS app with the same bundle ID. In an error or a list
  its identifier begins with `macos:`. All of it is in that one folder, also app groups and the keychain, and `skyroom state` clones that.
- Each process of an app has pasteboards of its own, also a general one. They are in its memory and gone with it
  ([pasteboard.md](pasteboard.md#the-macs-pboard)).
- `nsurlsessiond` and the font registry would keep files of the app in the user's home. A background download is an ordinary one,
  that of an `AVAssetDownloadURLSession` fails, and a font is registered only for the app.
- The keychain is a file in the profile ([keychain.md](keychain.md)). The user's is never asked: the sandbox keeps the app from
  `securityd`, so the older `SecKeychain` functions fail.
- A document has no earlier versions. `com.apple.revisiond` would keep them in a store of the whole volume, outside the app's folder, so
  the app can't reach it: `NSFileVersion` lists none and fails to add one with `NSCocoaErrorDomain` 512. AppKit would
  say so in an alert whenever an edited document closes, so the library sets what its "Don't ask again" does.
- **Folders that macOS guards** (`closed.h`), such as Documents, stay closed whatever the app is told to open. The first look into one,
  also by the server, has macOS ask the user, in a dialog that takes their keyboard. So unless SkyRoom has access already
  (`SRNeedsConsent`), the server refuses what a client names there, also for iOS apps, and doesn't look up the branch of a run from there.
  `skyroom test` copies the products of an `.xctestrun` file that lies there, with the command's own access.

## iCloud

Nobody is signed in to iCloud. The sandbox keeps the app from `cloudd`, `kvsd` and the services that know the accounts, so nothing gets
to the user's. `icloud.m` has CloudKit answer with the errors of a Simulator that is signed out. Without it CloudKit says that the
service is unavailable, and apps try again.

- `accountStatus` is `noAccount`, and what needs an account fails with `CKError.notAuthenticated`. `NSPersistentCloudKitContainer` opens
  its store and doesn't mirror it.
- The public database fails with `CKError.serviceUnavailable`. A Mac that is signed out can read it.
- `allLongLivedOperationIDs()` fails too, where it would be empty.
- `NSUbiquitousKeyValueStore` keeps its values in the profile. `ubiquityIdentityToken` is nil.
- An app that registers for push hears nothing.

## What is not isolated

The sandbox is there for mistakes, not for apps you don't trust.

- The app can't write to the home folder, nor read the data of other apps, Desktop, Documents, Downloads, Pictures, Movies, Music and
  other disks. It can read the rest of the home folder, and read and write what is outside of it, such as `/tmp` and `/Users/Shared`.
  It can also write what was chosen in a file panel ([docpicker.md](docpicker.md#macos-apps)).
- Of the folder of `geod` the app reads only the single files that `geod` gives it, each until it gives it back. They hold what a map shows
  of some cities from close up. What the user looked for in Maps is in the folder of Maps, which stays closed.
- Services of other apps on this Mac can be reached, also a helper of an installed copy of the app.
- The network is the Mac's. Whether macOS asks for access to the local network is untested.
- Every permission is denied without a question: camera, microphone, location, calendars, notifications and so on.
- A service of macOS that `isolateMacApp` doesn't list isn't there for the app. If one shows nothing, asks nothing and keeps nothing
  for the user, add it. `log show --predicate 'sender == "Sandbox"'` names what an app was denied.
- Links, documents and Apple events for other apps go nowhere. `app.openedURLs()` has the links, the log has what the app asked Finder to
  show.
- Media of a web view plays, muted, once the app itself resumes it with `setAllMediaPlaybackSuspended(false)` more often than it has
  suspended it. The page then gets the media keys.
- WebKit's processes keep folders named after the app in the user's temporary folder.
