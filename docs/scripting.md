# How `simrun eval` works

The API is described once, in the skill: [api.md](../skills/simrun/reference/api.md). This is what is behind it, in
`shims/app/script/`.

## The way of a script

- The module is in every app, but JavaScriptCore and UIKit's accessibility are loaded with the first script, or after the first
  frame with `--headless`.
- The server sends the source over Mach (`SR_MSG_SCRIPT_EVAL`) with a send right to a port made for this script. The app answers
  there with console lines, the snapshot and the result. A no-senders notification tells when the app is gone.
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
transition or request, up to 2 s.

- On the Mac's clock `tap`, `fill`, `type` and `press` return 100 ms after the first new frame, while a highlight may still fade.
  A transition or a request makes them wait for the last frame, as the back button moves on after the transition coordinator is
  gone.
- `waitForIdle`, screenshots, gestures and everything on a [virtual clock](determinism.md) wait until SimFramebuffer's count of
  frames stands still. A blinking caret doesn't count.
- While `animations` slows the app, these times grow by as much. The timeout of an action or `expect` starts again while a
  transition or the element's animation runs, up to ten times.
- While a view controller has a `transitionCoordinator`, UIKit can drop touches even on an alert whose buttons already answer
  `hitTest:`.
- A web page can drop a tap that comes right after another. So `fill`, `type` and `press` tap a field there again if it has no
  focus after 0.6 s.
- `scrollToEnd` moves 0.7 of a page at a time and lays out and commits each, so that every row of a lazy list appears. The last
  120 points are a real swipe, which hides bars.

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
- **A modal view hides its siblings.** UIDimmingView is modal too, next to its sheet, and is passed over.
- **Scrolling into view** is `_accessibilityScrollToVisible`, which SwiftUI implements for lazy stacks. Their off-screen cells
  report stale frames.
- **Web pages:** the tree is in WebKit's process, where only the system's clients reach it. `webpage.js` runs in the page instead,
  in a content world of its own.

### Where a tap goes

SwiftUI merges a card and the button on it into one element. A finger and XCUITest tap its middle, VoiceOver does what the button
does, whose name the element has. `tap()` goes by the name (`axtap.m`). The parts are the element's `automationElements`:

- the button that the element has its identifier from, or whose label is in its label,
- the first button, if nothing in the middle takes taps, as with a `Menu` in a list row,
- else the middle.

The point is hit-tested with UIKit's touches event, as a window that lets touches through may claim them when there is none. If
another view takes the touch, four other points are tried, then scrolling. What SwiftUI draws over an element in the same hosting
view can't be told, nor could XCUITest.

UIKit drops a touch on a view that is animated without `.allowUserInteraction` (`hitTest:` asks the delegate of each animation).
`tap()` waits for the end of such an animation.
