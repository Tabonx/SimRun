# scripting — JavaScript inside a running app

**Status: working, early.** `simrun eval` runs a JavaScript script inside a running app, on its main thread. The API
follows Playwright's, which coding agents already know: a snapshot of the screen as text with a ref for each element,
locators that find elements by role, name or identifier, actions that wait for their element and act through real
touches and keys (the same path as the window's mouse and keyboard, hid.md) and text through the app's input method
(textinput.md), and assertions. Scripts can also call
into Objective-C. Meant for automating UI checks, and for agents driving an app.

```bash
simrun eval Showcase 'app.snapshot()'
simrun eval Showcase --snapshot 'await app.getByRole("button", { name: "Keyboard" }).tap()'
simrun eval Showcase -f flow.js       # or a script on stdin: simrun eval Showcase < flow.js
```

```
$ simrun eval Showcase --snapshot 'await app.getByRole("button", { name: "Keyboard" }).tap()'
Snapshot after the script:
navigationBar:
  e34 button "Back" #BackButton
  e35 heading "Keyboard"
e17 image "Keyboard, Filled" #keyboard.fill
e18 text "Keyboard"
e22 textbox value="Type something…"
e28 button "Jump"
e29 button "Clear"
e30 text "0"
(2 more off screen: app.snapshot({ all: true }) lists them)
```

```js
// flow.js
await app.getByRole("textbox").fill("hello from JS");
await expect(app.getByText("3 words")).toBeVisible();
await app.press("Meta+j");                          // the page's ⌘J shortcut
await app.ref("e28").tap();                         // the Jump button, by its ref in the snapshot
await expect(app.getByRole("text", { name: "2", exact: true })).toBeVisible();
```

`simrun eval` prints the script's console output as it happens, then its value (strings as they are, anything else
as JSON), then with `--snapshot` the screen once the UI has settled. If the script has printed its last snapshot itself,
only what has changed since follows, or nothing. A thrown exception, a failed assertion included,
goes to stderr with where it was thrown, and the exit status is 1 ([cli.md](cli.md) has the others, and `--json`):

```
$ simrun eval Showcase 'await app.getByRole("button", { name: "Jmp" }).tap({ timeout: 1000 })'
Error: tap: timed out after 1000 ms waiting for getByRole('button', { name: 'Jmp' }): no element matches. Similar: e28 button "Jump"
    at script.js:1:51
```

`tests/checks/showcase.js` and `tests/checks/swiftui.js` drive the Showcase and SwiftUI test apps through most of the
API, and are part of `make check` ([checks.md](checks.md)). `overlays.js` does the same for the Overlays app: alerts, dialogs, sheets,
covers, popovers, menus, search, nested pages, a web view, and taps on merged and covered elements.

For coding agents there is a skill, `skills/simrun`: how to launch an app and wait for it, the snapshot → act →
`expect` loop, which locators to prefer, how this differs from Playwright, and what each error means. SimRun.app
carries it; `simrun skill install` copies it to `~/.agents/skills` (`--project` for the current project, `--dir` for
anywhere else; `--claude` also links Claude Code's `~/.claude/skills` to it), and `simrun skill` prints it.

## What a script is

- The body of an async function: `await` works at top level. A script that is one expression has that value; a longer
  one returns its value with `return` (`const x = 5; return x * 2`). Only a last `app.snapshot()` needs none.
- It runs on the app's main thread, so it can touch UIKit directly. While it awaits, the app runs normally (taps get
  handled, animations play); a script that doesn't await blocks the app, for 10 s at most, then it is stopped.
- It ends with its client: when `simrun eval` is interrupted, or after `--timeout` (60 s). The error then says what the
  script was waiting for. Nothing of it runs any more, and the app goes on. Only a call into Objective-C that doesn't
  return can't be stopped.
- An action or assertion without `await` is reported on stderr with its line. The script ends once it has finished, and
  fails if it does.
- All scripts of an app share one JavaScript context: `globalThis.x = …` in one script is there in the next. Each
  script gets its own `console`; output after a script has finished goes to the app's stderr.
- Several scripts can run at once (they interleave at their awaits).

## The API

Globals: `app` (also as `page`), `expect`, `objc`, `sleep(ms)`, `setTimeout`, `clearTimeout`, `console`. They can't be reassigned, so
a script can't break the next one by accident.

**The screen.** `await app.snapshot({ all, diff })` is the screen as text, as above: the accessibility elements on screen in
reading order, inside the semantic containers they are in (navigation bar, tab bar, toolbar, list, table, landmark,
labelled group, web view, menu, popover). Each line is `ref role "name" value= #id states`:

- roles: `button`, `link`, `image`, `heading`, `text`, `textbox`, `searchbox`, `switch` (value `on`/`off`),
  `slider`, `tab`, `key`, `element` (anything else)
- states: `selected`, `disabled`, `focused`, and with `all`, `offscreen`
- a ref names the same element in later snapshots for as long as it exists; when it is gone, an element that looks the
  same (role, name and id, or role and id) takes the ref over
- a line indented under an element is something else to tap within it (see [taps](#where-a-tap-goes))
- with `diff`, only what is new (`+`) or different (`~`) since the last snapshot and the refs that are gone, or the whole
  screen if that is shorter or if elements that stayed have changed their order or their group

**Locators** find elements again each time they are used, so they keep working while the UI re-renders:

| | |
|---|---|
| `app.getByRole(role, { name, exact, selected, disabled })` | by role, and name (the accessibility label) |
| `app.getByText(text, { exact })` | by name |
| `app.getByLabel(text, { exact })` | controls (anything but text and headings) by name |
| `app.getByTestId(id)` | by accessibility identifier, exactly (or a RegExp) |
| `app.getByPlaceholder(text, { exact })` | text fields by their placeholder, while they are empty |
| `app.ref("e12")` | the element a snapshot showed with that ref |
| `.first()`, `.last()`, `.nth(i)`, `.filter({ hasText, hasNotText, visible })` | narrowing down |

Names match case-insensitively by substring, exactly with `exact: true`, or by a RegExp.

Actions on a locator wait for the element to exist, be the only match (else they fail at once, listing the matches),
be on screen (scrolling it into view if needed), be enabled and stop moving, with no page or sheet coming in or going
out, and for a tap not be covered; then they act and wait for the UI to settle.
They take `{ timeout }` (ms; default 5000, `app.setDefaultTimeout(ms)`). When nothing matches before the timeout, the
error lists elements with similar names.

| | |
|---|---|
| `tap()`, `longPress({ duration })` | the element: its activation point, or the button in it that it is named after ([below](#where-a-tap-goes)) |
| `dragTo(locator, { hold, duration, sourcePosition, targetPosition })` | press for `hold` ms (550) until iOS lifts it, then move it onto the other element ([dragdrop.md](dragdrop.md)) |
| `swipe("left", { duration })` | a finger over the middle half of the element |
| `fill(text)` | focus the text field, replace its text in one edit. A slider, a picker wheel or whatever else is adjustable: set it to a value, written as the snapshot shows it (`"9"` for `9 of 10`) |
| `type(text)` | focus the text field, type at the cursor one character at a time (`\n`, `\t`: the Enter and Tab keys) |
| `press(key)` | a key, Playwright's names: `"Enter"`, `"Meta+A"`, `"Shift+Tab"`, `"ArrowDown"` |
| `scrollIntoView()` | |
| `scrollToEnd({ edge })` | what the element is in, a carousel for one, as `app.scrollToEnd` |
| `activate()` | the element's accessibility action (a VoiceOver double tap), for when a tap can't reach it |
| `count()`, `all()`, `isVisible()`, `isEnabled()` | right now, no waiting |
| `info()`, `text()`, `value()` | the element's record, name, value (waits for it to exist) |
| `waitFor({ state })` | `"visible"`, `"hidden"`, `"attached"` or `"detached"` |

Playwright's names work where ours differ (`js/playwright.js`), as agents write them from memory: `click`, `textContent`,
`inputValue`, `check`, `clear`, `boundingBox`, `page.locator("#id")`, `page.waitForTimeout`, `page.keyboard` and more. For
a name there is not, the error lists those there are.

**Assertions** on a locator retry until they hold or the timeout passes: `await expect(locator).toBeVisible()`, and
`toBeHidden`, `toBeAttached`, `toBeEnabled`, `toBeDisabled`, `toBeSelected`, `toBeChecked`, `toBeFocused`, `toHaveText(t)`, `toContainText(t)`,
`toHaveValue(v)`, `toHaveCount(n)`; `.not.` negates; the last argument can be `{ timeout }`. On any other value they
check once: `expect(n).toBe(3)`, `toEqual`, `toContain`, `toMatch`, `toBeTruthy`, `toBeFalsy`, `toBeGreaterThan`,
`toBeLessThan`, `toBeCloseTo`, `toHaveLength`, `toBeNull` and so on.

**Raw input and the rest of `app`:**

| | |
|---|---|
| `app.tap(x, y)`, `app.longPress(x, y, { duration })`, `app.swipe(x0, y0, x1, y1, { duration })` | touches at scene points. With `settle: false` they return when the finger is up, to touch what still moves |
| `app.scrollToEnd({ edge, timeout })` | what is in the middle of the screen, to its `"bottom"` (default), `"top"`, `"left"` or `"right"`, however much loads on the way; `false` if the end keeps moving away for `timeout` ms (10000) |
| `app.scrollTo(locator, { edge, timeout })` | the same, but only until the element is on screen, for a row of a long list that doesn't exist yet |
| `app.crown(delta, { duration })` | watchOS: the Digital Crown turned as a scroll of `delta` points would turn it (positive: down), through hid like the Mac's scroll wheel ([watchos.md](watchos.md#the-digital-crown)); throws in an iPhone app |
| `app.type(text)` | text, into whatever text input has keyboard focus |
| `app.press(key)` | a key, into whatever has keyboard focus |
| `await app.set({ appearance: "dark", … })`, `app.settings()` | switch what `simrun set` does ([fidelity.md](fidelity.md#settings)); what is set. `set` returns a sentence if the app doesn't turn to the `orientation`. `locale` and `layout-direction` start the app again, which ends the script |
| `app.waitForIdle({ quiet, timeout })` | until no frame has been drawn for `quiet` ms (100), at most `timeout` ms (2000) |
| `app.clock`, `app.route(…)`, `app.unroute(…)`, `app.network` | the app's time, and its HTTP requests ([determinism.md](determinism.md)) |
| `app.openedURLs(pattern)`, `await app.waitForOpenedURL(pattern, { timeout })` | the URLs the app has opened in other apps or itself ([system.md](system.md#urls)) |
| `await app.screenshot({ path })` | the screen once it has settled, into a PNG. The path is relative to the folder of `simrun`, which gets missing folders. SimRun writes the file, as `--sandbox` keeps the app from it, and only one that ends in `.png` |
| `app.screen()` | `{ width, height, scale }`, in points |
| `await app.ax.elements({ all })` | the elements as records: `{ ref, role, name, value, id, traits, selected, disabled, focused, frame, visible, visibleFrame, tapPoint, groups, node, parts? }`; `node` is `{ id, own }`, the layer of its view in `simrun inspect` and whether that view holds nothing but it, or a web page. It is null before the first look at the layers |
| `await app.ax.at(x, y)` | the elements whose frames hold a point, covered ones too, the smallest first: such records with `locator`, the source of the locator that finds it: `app.getByRole('button', { name: 'Play' })`. `simrun inspect --at` names the one that one sees |
| `await app.ax.tree({ all })` | the raw accessibility tree with class names (`all`: with containers) |
| `app.views()` | the view hierarchy |

**What iOS does:** `system` performs what the commands do ([system.md](system.md)): `openURL(url)`, `background()`,
`foreground()`, `lock()`, `unlock()`, `memoryWarning()`, `push(payload, { tap, action, text })`, `notifications()`,
`tapNotification(id, { action, text })`, `deliverNotification(id)`, `privacy(action, service)`,
`setLocation({ latitude, longitude })` or `({ route: […], speed })`, `widgets({ directory })`,
`intents()`, `performIntent(name, parameters)`, `intentOptions(name, parameter, text)`, `backgroundTasks()`,
`runBackgroundTask(id, { expireAfter })`, `store(action, value)`, `icloud(action, value)`,
`addMedia(path, …)` and `state()`.

**What iOS shows around the app:** `springboard` finds and taps permission alerts, banners, widgets, Live Activities and
the Home Screen, with the locators of `app`, and has `snapshot()`. It needs `springboard=on` ([springboard.md](springboard.md)).

**Web pages:** `web` drives the page in front, in a `WKWebView`, a `SFSafariViewController` or a web sign-in:
`snapshot()` (the page as text, with a selector for each control), `click(selector)`, `fill(selector, text)`,
`waitFor(selector)`, `evaluate(function, …args)`, `url()` and `title()`. A selector is CSS or `text=Sign in`.

**Objective-C:** `objc.send(target, "selector:with:", …args)` sends a message; `target` is an object from an earlier
call or a class name. Objects (NSString, NSNumber, NSArray, NSDictionary become JS values), classes, selectors (as
strings), booleans, numbers and CGPoint, CGSize and CGRect convert both ways. An Objective-C exception is thrown in the
script. `objc.class(name)`, `objc.describe(obj)`, `objc.methods(className, filter)` and `objc.classes(filter)` explore
the runtime.

`SCRIPT_DISABLE=1` launches an app that can't run scripts; `SCRIPT_VERBOSE=1` logs
timings to its stderr.

## How it works

The script module (`src/sim/shims/app/script/`, in app.dylib) runs in every app. It links only what apps load anyway; JavaScriptCore is loaded on the first
script and UIKit's accessibility support after it, so an app that is never scripted pays for neither. An app launched
with `--headless` is there to be scripted: it loads both in the background after its first frame.

```
simrun eval ──unix socket──▶ SimRun ──Mach──▶ the script module (in the app)
  { action: eval,             finds the        SR_MSG_SCRIPT_EVAL: the source (out of line), flags (snapshot)
    instance, source,         instance          and a send right to a port SimRun made for this one script
    snapshot? }
  ◀── { log } … { snapshot } ◀── drains that ◀── SR_MSG_SCRIPT_OUTPUT: each console line, the snapshot, then the
      { result | exception }     port off its    result or exception; then it releases the right
                                 main thread
```

- At start, the script module sends SR_MSG_SCRIPT_HELLO with its port to the session port (`mach_ports_lookup()[0]`),
  as the hid module does with its input port (protocol.h). It starts only in the app, not in the helpers it spawns, so
  nothing else says hello in its place.
- SimRun asks for a no-senders notification on each script's reply port: if the app exits or crashes mid-script, the
  client gets `{ error: "the app went away before the script finished" }` instead of waiting forever.
- The reply port's queue limit is raised to the maximum, and SimRun drains it on a queue of its own, so a script
  printing thousands of lines doesn't stall (3000 lines arrive in order).
- SimRun cancels a script with SR_MSG_SCRIPT_CANCEL, sent with the same reply port, which is what names the script. The
  port has to stay until the app has answered: a right in a message to the app arrives dead if its port is gone.

The library is split by concern (`src/sim/shims/app/script/`): `script.m` (the channel to SimRun), `context.m` (the JSContext,
timers, running a script), `ui.m` (touches and keys through the hid module, the frame count, the view dump), `ax.m` (the
elements: roles, states, visibility, refs, reading order, scrolling into view), `axload.m` (loading UIKit's accessibility
support), `axtap.m` (where a tap goes, running transitions), `axweb.m` (web views' elements), `axremote.m` (those of widgets and Live Activities, which another process draws) and `objcbridge.m`; on top of them the
API in JS, `js/core.js` (formatting, waiting), `playwright.js` (its names), `keyboard.js`, `slider.js` (`fill` on what is adjustable), `webpage.js` (runs in web pages), `snapshot.js`, `locator.js`, `expect.js`, `run.js` (what a script
has going on) and `app.js` (the globals). The Makefile embeds the JS files (`xxd -i`); each loads as the body of `function (native, internal)`,
so the native functions and the modules' shared internals never become globals, and each has its own source URL
(`simrun/locator.js`) for its own stack traces, while a script's exception shows only `script.js` frames.

**Waiting for the UI to settle** takes 100 ms of a responsive main thread with no pending input, transition or
request, up to 2 s. A tap can stall the main thread while SwiftUI builds a page, before the first frame of the push.
While a view controller has a `transitionCoordinator`, UIKit can drop touches even on an alert whose buttons already
answer `hitTest:`.

On the Mac's clock, `tap`, `click`, `fill`, `type` and `press` can return while a highlight fades or a switch animates:
100 ms after the first new frame. A busy main thread starts these 100 ms again. A transition or a request makes them wait
for the last frame too, as the back button still moves after the transition coordinator is gone.
`app.snapshot()` and `--snapshot` after one of them wait on, until the picture has stood still for 100 ms or 300 ms have
passed since that first frame. A result that comes later than the app's first reaction needs `expect`: on a screen that
stands still the wait is over before it.
While the setting [`animations`](fidelity.md#the-speed-of-animations) slows them, the 300 ms and the 2 s grow by as much:
at `0.1` to 3 s and 20 s, and so do the 100 ms of `waitForIdle` and a screenshot, for a pause in an animation is longer too.
So a tap that opens a sheet returns after 5 s, when it is there. The timeout of an action, `waitFor`
or `expect` starts again while a transition or the element's animation runs, up to ten times its length. So a wrong name
still fails after 5 s. A `quiet` or `timeout` given to `waitForIdle` stays as it is. Faster animations change no limit.

`app.waitForIdle()`, screenshots, other gestures, touches that SpringBoard takes, whose transitions the app doesn't know,
and actions on a [virtual clock](determinism.md) always wait for SimFramebuffer's count of presented frames
(`SimRunFBChangeCount`) to stand still.
Frames in which only the text cursor blinks don't count.
A wait for a still picture resumes only one that ended with a still picture. If the frame is unchanged and no script has
touched the app or called `objc.send` since, one more look a frame later is enough.

A page can drop a tap that comes right after another, so `fill`, `type` and `press` tap a field in a web page once more if
it has no focus after about 0.6 s.

**Scrolling to an end** (`app.scrollToEnd`) moves the scroll view under the point by 0.7 of a page at a time, two frames
each, so every row of a lazy list appears as it does under a finger. Each page is laid out and committed at once: a busy
main thread could otherwise get to the next one first. The last 120 points are a real swipe: it hides or
minimizes bars as a finger does. The scroll indicators go right away instead of 0.8 s later.

## JavaScriptCore

- Loaded with `dlopen` and used through `NSClassFromString`; the script module doesn't link it, so apps that never run a
  script don't pay for it.
- `dlopen` itself takes ~1 ms (JavaScriptCore is in the shared cache). Creating the first `JSContext` takes 5–125 ms,
  ~100 ms typically. Later scripts cost only what they do (0.3–5 ms for small ones).
- Scripts are compiled with `evaluateScript:withSourceURL:` (`script.js`) as `(async function (console) { return
  (<script>\n) })`, or with the script as statements when that isn't valid. Compiling only defines the function, so
  trying both is harmless, and the wrapper sits on the script's first line, so the lines in stack traces are the
  script's (columns on line 1 are corrected for the wrapper).
- Promises work without an event loop of our own: JSC drains microtasks when the outermost call into JS returns, so
  `setTimeout` (a `dispatch_after` on the main queue) is all that's needed.

- `JSContextGroupSetExecutionTimeLimit` (private) stops `while (true)`. JSC asks a callback after that much CPU time and
  ends the script with an exception JS can't catch if it says so. It asks once: when the answer is to go on, the limit
  has to be set again in the callback, or JSC never asks any more.
- A script is cancelled by abandoning it. Its timers don't fire, and as nothing settles the promises it awaits, it never
  goes on. Which script runs is noted around each call into JS (`SRInScript`, context.m): promise reactions drain before
  the outermost call returns, so they count to the same script.
- A call without `await` is one whose promise nobody called `then` on (`run.js`): `await`, `Promise.all` and `return` all do.

## The accessibility tree

Walking from the windows the way an AX client does (`isAccessibilityElement`; `accessibilityElements` or
`accessibilityElementAtIndex:` on containers, else subviews) finds **nothing** in a SwiftUI app by default: the hosting
view has no accessibility children, and even UIKit's own labels aren't elements. UIKit loads its accessibility support
only when the `ApplicationAccessibilityEnabled` setting (`_AXSApplicationAccessibilityEnabled()`, libAccessibility) is
on at launch:

| Attempt | Result |
|---|---|
| `_AXSApplicationAccessibilitySetEnabled(1)` after launch | the setting changes, nothing else happens (the change notification doesn't reach the app, or isn't acted on) |
| `_AXSSetAutomationEnabled(1)` after launch (what KIF does, before launch) | nothing |
| `-[UIApplication _accessibilityInit]` with the setting off | nothing |
| Both settings on, then launch | full tree; ~70 AX bundles loaded at launch |
| **Setting on, `-[UIApplication _updateApplicationAccessibility]`, setting off again** | **full tree** |

The last one is what UIKit does at launch, and what `SREnsureAX` (ax.m) falls back to. Turning the setting off right away
matters: it is stored in the shared `com.apple.Accessibility` preferences, so every app launched while it's on would
load accessibility at launch. Once loaded, the support stays, and the tree keeps following the UI after the setting is
turned off (verified across navigation pushes and pops).

### Loading only what the screen needs

UIKit's own way takes seconds and doesn't say when it is done. It loads UIKit.axbundle (about 0.8 s, nearly all of it dyld
loading 446 libraries), then in the background the bundle of every framework in the process, some 75, most of them there
only because UIKit.axbundle brought them. A timer applies them to existing views 0.5 s after the last one, and
UIKit.axbundle installs 189 of its 410 categories another second later (UIStepper's buttons among them). A first
snapshot had to wait until nothing had changed for 1.2 s.

`axload.m` does this instead:

- UIKit.axbundle is loaded on a background queue after the app's first frame. A script that needs it waits for it and
  lends it the main thread's priority. JavaScriptCore is loaded first: asking dyld for it would wait for the bundle.
- `AXCodeLoader` is told that it is loading bundles already, so that it doesn't.
- As the walk meets a class, the bundle of the framework it comes from is loaded, by the runtime's own table
  (`mainbundles.axbundlemap`), and the walk starts over. Most apps need SwiftUI.axbundle and little else.
- The delayed categories are installed at once, and the views updated without the timer.
- SwiftUI puts a lazy grid's off-screen elements in order a turn of the run loop after it is first asked, so the first
  snapshot is done once two looks 20 ms apart are the same.

First `app.snapshot({ all: true })` 4 s after launch with `--headless`, `simrun eval` included, on an M1 MacBook Air (median
of 9 alternating launches, load average 2 to 11):

| | UIKit's way | axload.m |
|---|---|---|
| Showcase | 3130 ms | 270 ms |
| SUI | 3855 ms | 250 ms |
| a large SwiftUI app | 2850 ms | 339 ms |

Launching takes as long as before. `tests/scripts/ax-same.sh <App.app>` checks that nothing is lost: it opens every page
the first screen leads to, once with `SCRIPT_AX_FULL=1` (UIKit's way), and compares the snapshots.

`tests/reference/axref.sh <simulator udid> <App.app> <steps file>` prints the tree XCUITest sees in the real Simulator, to
compare with.

### Elements

What the tree looks like (Showcase's Keyboard page, trimmed):

```
SwiftUI.AccessibilityNode [image] "Keyboard, Filled" id=keyboard.fill (27,140 30x19)
SwiftUI.AccessibilityNode [text] "Keyboard" (82,126 99x26)
SwiftUI.VerticalTextView [textEntry] value="Type something…" (44,252 378x22)
SwiftUI.AccessibilityNode [button] "Jump" (32,583 91x34)
SwiftUI.AccessibilityNode [button] "Clear" (133,583 89x34)
UIAccessibilityBackButtonElement [button] "Back" id=BackButton (20,62 44x44)
UILabel [header] "Keyboard" (195,74 76x21)
```

Labels, values, traits and identifiers are what locators need. Frames are in screen points, which are scene points
here, so they go straight to `SRHIDTouch`. SF Symbol images get the symbol's name as their identifier.

How the elements become what scripts see (ax.m):

- **Roles** come from traits: textEntry (private, 1 << 18) is a textbox, or a searchbox with searchField; UISwitch or
  toggleButton a switch (value "1"/"0" read as on/off); adjustable a slider; a button in a tab bar a tab; then header,
  link, button, image, staticText. `focused` is the private isEditing trait (1 << 21) or first responder.
- **Reading order**: where a container gives its children in order (`accessibilityElements`, as SwiftUI's hosting views
  do), that order. Where the children are just subviews, whose order is stacking order, VoiceOver's: a navigation bar
  first, tab bars and toolbars last, the rest by the position of their first element. Without this, a List's section
  headers (supplementary views, after the cells among the collection view's subviews) came after their rows, and the
  navigation bar (after the page in the layout container) came last.
- **Ask a container for its children before anything else**: asked for its label or traits first (to find out
  whether it's a semantic group), UIStepper answers `accessibilityElements` without its buttons.
- **A modal view hides its siblings** (`accessibilityViewIsModal`), as for VoiceOver. XCUITest lists what is behind an
  alert or a sheet too. UIDimmingView is modal as well, next to the sheet it belongs to, and is passed over.
  An action on what an open menu hides fails after a second, unless the call has a timeout of its own: only a tap or
  Escape closes most menus. What a popover, a sheet or an alert hides is waited for, as the app may be about to close it.
- **Scrolling into view** uses `-[NSObject _accessibilityScrollToVisible]`, what VoiceOver does for its cursor; SwiftUI's
  AX bundle implements it for lazy stacks, whose off-screen cells report stale frames (several at the same y below the
  screen), so scrolling by frame wouldn't find them. The nearest scroll view's `scrollRectToVisible:` is the fallback.
- **Refs** are kept in a weak map from element object to "eN", so an element keeps its ref for as long as it lives;
  snapshot.js remembers each ref's role, name and id, and gives the ref of an element that is gone to a new one that
  looks the same.
- **Web pages**: a web view has one child, an AXRemoteElement whose tree is in WebKit's process, where only the
  system's accessibility clients can reach it. `webpage.js` runs in the page instead, in a content world of its own, and
  lists what a screen reader would stop at. Frames from another site are left out.

### Where a tap goes

SwiftUI merges a card and the button on it into one element (`accessibilityElement(children: .combine)`). A finger, and
XCUITest, tap the middle of it, the card; VoiceOver does what the button does, whose name the element has. `tap()` goes
by the name (axtap.m). The parts an element was merged from are its `automationElements`:

- the button the element has its identifier from, or whose label is in its label, is what gets tapped
- if nothing in the element's middle takes taps, its first button (a `Menu` in a list row opens only from its label)
- otherwise the middle: a poster named after the show opens it, whatever small button is on it

The other parts that can be tapped are in the snapshot below the element. Checked against XCUITest in the Simulator with
the Overlays app: raw touches at the same points do the same there.

The point is then hit-tested with UIKit's touches event, as UIKit does (a window that lets touches through may claim them
when there is no event). If a view that isn't the element's takes the touch, four other points of the element are
tried, then scrolling. So it is for a list's row whose touch goes to a view above the list: below the status bar a tap
scrolls to the top. What SwiftUI draws over an element in the same hosting view can't be told this way, nor could
XCUITest: it calls such elements hittable.

UIKit drops a touch on a view, or on what is in it, while the view is animated without `.allowUserInteraction`:
`-[UIView hitTest:withEvent:]` asks the delegate of each of its layer's animations. `tap()` waits for the end of such an
animation of the element's view or of one it is in, and for no other.

## Gotchas found

- **Descriptors leak into the app's children.** The app spawns helpers (MTLCompilerService when it compiles new
  shaders, typically on the first visit to a page; WebKit's processes), and they inherit every descriptor that isn't
  close-on-exec. In the spike, which used a unix socket per app, a connection inherited by such a helper never saw
  EOF after the app closed it, and two scripts hung their client this way. The Mach channel avoids that by design.
  SimRun had the same leak with its own descriptors.
- **The first action could time out while accessibility loaded.** The 4–5 s load counted against the action's 5 s
  timeout, which then ran out during the stability check ("keeps moving"). `internal.poll` now loads first and
  starts its clock after.
- Loading WebKit.axbundle and WebCore.axbundle logs a duplicate-class warning (`UIAccessibilityLoaderWebShared`).
  It looks harmless.

## Next steps

- Try the iOS 26.5 and 18.6 runtimes, and watchOS. The loading was worked out on iOS 27.3 and falls back to UIKit's own
  where a class or method it needs is missing.
