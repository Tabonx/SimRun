# How `skyroom eval` works

The API is described once, in the skill: [api.md](../skills/skyroom/reference/api.md). This is what is behind it:
the engine in `src/script/`, which knows no platform, and what it takes from iOS (`platform.h`) in `shims/app/script/`. For macOS apps
that is in `src/mac`, as [macos.md](macos.md#looking-at-the-app) describes.

## The way of a script

- The module is in every app, but JavaScriptCore and UIKit's accessibility are loaded with the first script, or after the first
  frame with `--headless`.
- The server sends the source over Mach (`SR_MSG_SCRIPT_EVAL`) with a send right to a port made for this script. The app answers
  there with console lines, the snapshot and the result. A no-senders notification tells when the app is gone.
- Each action tells the server when it reaches the app (`internal.sent`). A failure names the last of them, also after a crash or a
  main thread that hangs, when the app can't be asked any more.
- `SR_MSG_SCRIPT_CANCEL` names the script by the same reply port. The port has to stay until the app has answered, since a right
  in a message arrives dead if its port is gone.
- A Mach channel and not a socket: helpers that the app spawns inherit every descriptor that isn't close-on-exec, and the client
  would never see the end.
- The JS files load as the bodies of functions with `native` and `internal`, so nothing internal is a global.

## JavaScriptCore

- The first `JSContext` takes about 100 ms, later scripts only what they do.
- A script is compiled as `(async function (console) { return (<script>) })`, or as statements when that isn't valid.
- JSC drains promise reactions when the outermost call into JS returns, so `setTimeout` is all the event loop there is.
- `JSContextGroupSetExecutionTimeLimit` (private) stops `while (true)`. JSC asks its callback once: to go on, the limit has to be
  set again in the callback, or it never asks more.
- A script is cancelled by abandoning it: its timers don't fire and nothing settles its promises.
- A call without `await` is one whose promise nobody called `then` on. `await`, `Promise.all` and `return` all do.

## Waiting

An action waits for its element, acts, and waits for the UI to settle: 100 ms of a responsive main thread with no pending input,
transition or request, up to 2 s. If the app is still handling the input then, as when the on-screen keyboard is slow to answer,
`tap`, `fill`, `type` and `press` go on waiting for the default timeout (`app.setDefaultTimeout`) or their own longer one, and
fail after it.

- On the Mac's clock `tap`, `fill`, `type` and `press` return 100 ms after the first new frame, while a highlight may still fade.
  A transition or a request makes them wait for the last frame, as the back button moves on after the transition coordinator is
  gone.
- `waitForIdle`, screenshots, gestures and everything on a [virtual clock](determinism.md) wait until SimFramebuffer's count of
  frames stands still, and none is more than 60 ms late. A blinking caret doesn't count.
- No limit grows while `animations` slows the app: a tap that opens a sheet then returns after 2 s, before the sheet is there.
- While a view controller has a `transitionCoordinator`, UIKit can drop touches even on an alert whose buttons already answer
  `hitTest:`.
- A web page can drop a tap that comes right after another. So `fill`, `type` and `press` tap a field there again if it has no
  focus after 0.6 s.
- `scrollToEnd` moves 0.7 of a page at a time and lays out and commits each, so that every row of a lazy list appears. The last
  120 points are a real swipe, which hides bars, unless it would start on the wheel of a picker and turn it.

## The accessibility tree

Walking the tree as an accessibility client does finds **nothing** in a SwiftUI app at first. UIKit loads its accessibility
support only when the setting is on at launch:

| Attempt | Result |
|---|---|
| `_AXSApplicationAccessibilitySetEnabled(1)` or `_AXSSetAutomationEnabled(1)` after launch | nothing |
| `-[UIApplication _accessibilityInit]` with the setting off | nothing |
| the setting on, `-[UIApplication _updateApplicationAccessibility]`, the setting off again | **the full tree** |

The setting is stored in the preferences all apps of a data directory share. Left on, every app would load accessibility at
launch.

### Loading only what the screen needs

UIKit's way takes 3 to 4 s and doesn't say when it is done. It loads UIKit.axbundle, whose 446 libraries bring some 75 more
bundles, a timer applies them 0.5 s after the last, and 189 of 410 categories come a second later. `axload.m` takes 0.3 s:

- UIKit.axbundle loads on a background queue. JavaScriptCore is loaded before it, as dyld would make it wait.
- `AXCodeLoader` is told that it is loading bundles already, so that it doesn't.
- As the walk meets a class, the bundle of its framework is loaded, by the runtime's table (`mainbundles.axbundlemap`), and the
  walk starts over.
- The delayed categories are installed at once.
- SwiftUI puts a lazy grid's off-screen elements in order a turn of the run loop after it is first asked. So the first snapshot is
  done once two looks 20 ms apart are the same.

`tests/scripts/ax-same.sh <App.app>` compares the snapshots of both ways (`SCRIPT_AX_FULL=1` is UIKit's),
`tests/reference/axref.sh` prints what XCUITest sees in the Simulator.

### Elements

- **Private traits:** 1 << 18 is a text entry, 1 << 21 is being edited.
- **Reading order** is a container's `accessibilityElements`. Plain subviews are in stacking order, so there VoiceOver's order is
  used: the navigation bar first, tab bars and toolbars last, the rest by position.
- **Ask a container for its children before anything else.** Asked for its label first, `UIStepper` answers without its buttons.
- **What presents a page** is known by the view's controller, `-[UIView _viewDelegate]`: `nextResponder` isn't it in SwiftUI. The `dialog` of a
  snapshot is a `UIAlertController`'s, a `sheet` one that a `UISheetPresentationController` presents.
- **A modal view hides its siblings.** UIDimmingView is modal too, next to its sheet, and is passed over.
  WebKit's bubble about a field of a form is modal too, but the page below takes touches, so both are there.
- **Scrolling into view** is `_accessibilityScrollToVisible`, which SwiftUI implements for lazy stacks. Their off-screen cells
  report stale frames.
- **Web pages:** the tree is in WebKit's process, where only the system's clients reach it. `webpage.js` runs in the page instead,
  in a content world of its own, in iOS and macOS apps alike (`src/script/web.m`).

### Refs in a list

A list shows another row with the same cell, so a ref also belongs to its row (`gRow` in `ax.m`):

- **A cell is another row** once the list has asked for it again. `SRWatchReuse` notices that in the methods that apps call for a cell.
- **`reconfigureItems`** asks for the same cell to fill it anew. With a diffable data source that is the same row, which
  stays (`SRWatchRefills`). Any other data source is asked by place, where another row can be.
- **After `reloadData`, or back from off screen,** the refs of a row are new, also if it is the same one. Two rows can say the same, so
  what a cell shows doesn't tell. A new ref costs a snapshot, a wrong one taps another row.
- **A table's cell** hands out the elements in it without the views around them, so a list in a row is found from the element.
- **A view under another `tag`** is another element, in a list or not (`SRRefOf`): React Native keeps views and uses them again. If nothing
  else looks like that element, it takes the ref over all the same.
- **One that SwiftUI made anew,** in the same row or outside of a list, takes a ref over if no other element is or was like it. In a
  plain stack nothing tells that the one in place of the other is another row.

### Where a tap goes

SwiftUI merges a card and the button on it into one element. `tap()`, like a finger and XCUITest, taps its middle (`axtap.m`),
`activate()` does what the button does, as VoiceOver. If nothing in the middle takes taps, the tap goes to the first button without
a name among the element's `automationElements`, as with a `Menu` in a list row.

The point is hit-tested with UIKit's touches event, as a window that lets touches through may claim them when there is none. If
another view takes the touch, four other points are tried, then scrolling. What SwiftUI draws over an element in the same hosting
view can't be told, nor could XCUITest. In a web page UIKit and AppKit see only the web view, so the page is asked too, at the same points
and four near the ends, and only before an action: `elementFromPoint`, in each frame and shadow on the way to the element.

UIKit drops a touch on a view that is animated without `.allowUserInteraction` (`hitTest:` asks the delegate of each animation).
`tap()` waits for the end of such an animation.

## The audit

`app.audit()` (`audit.js`) tells only what is surely wrong, since an agent changes good code for a false finding. The limits come from
measuring Apple's own apps.

| Finding | Why so |
|---|---|
| no name | A field that shows a placeholder is left out, and what no app names: the dots of a page control and the arrow of a button with a menu. |
| contrast under 2.5 | WCAG wants 4.5, but the system's gray has 3.4 on white and 2.9 on glass. Its `tertiaryLabel` has 1.7 and is found. |
| a title cut with "…" | Only the one line of a control. A text by itself, or one of several in a card, is often cut on purpose. Wrong for a title that ends with "…" itself if the control has another name, as "Edit…" named "Edit profile". |
| touches in less than 28x28 points | The least in Apple's guidelines. 44 would find `UIStepper`. Only in UIKit: SwiftUI takes touches 15 points around a button, so its frame says nothing. |

- **Texts are measured on the Mac** (`inspector/texts.m`), in the copy of the [layer tree](inspect.md#colors-and-contrast) and one screenshot. The script
  asks for them with `SR_SCRIPT_ASK`, as for a screenshot.
- **A layer doesn't say that it is a text,** so it has to look like one: wide, with three shapes on one line that aren't all as wide.
  Charts, dashed lines and most symbols aren't, and an element with the role `image` is left out. An ellipsis is its
  last three shapes, which works the same in UIKit, SwiftUI and AppKit.
- **What has something in front of it is left out.** A text below glass or a blur is still seen a little.
- On a screen that never stands still it looks twice and keeps what it finds both times, as a text that fades in is faint for a moment.
- **Covered elements and equal names** are left out: in Apple's apps nearly all of those were rows below a bar and the like.
  So are controls that overlap: the tabs of iOS do, and a row does with a button at its end.
- **The on-screen keyboard** is iOS's, and its empty suggestions are buttons without a name. What the app puts above or in its place counts.
- Not found: a text cut without "…" or in its second line, and a contrast that `inspect --at` calls unknown.
- Apple's `performAccessibilityAudit()` needs a service outside the app and Vision's models. What of it is in the app (`UIAccessibility`) finds cut
  texts on iOS, but macOS doesn't have it.
