# skyroom eval: the API

The globals are `app` (also as `page`), `expect`, `system`, `springboard`, `web`, `objc`, `sleep(ms)`, `setTimeout`,
`clearTimeout`, `performance.now()` and `console`.

## The command

```
skyroom eval <pid | app> [-p <profile>] [--snapshot] [--timeout <s>] [--json] [<script> | -f <file>]
```

- **Where the script comes from:** the argument, the file (`-f -` for stdin), or stdin when there's no argument.
- **What it prints:** `console.log`, `console.info`, `console.warn` and `console.error` print as they happen. The
  script's value comes next: strings as they are, anything else as JSON. A script of several statements has the
  value it returns; a last `app.snapshot()` needs no `return`. With `--snapshot`, the screen follows as
  text once the UI has settled, under the heading "Snapshot after the script:", or "Snapshot after the script failed:". If the
  script has printed its last snapshot itself, only what has changed since follows, or nothing.
- **What went wrong in the app** since the last script follows as warnings on stderr: errors and faults that it or a library in it logged
  with `Logger` or `os_log`, and in an iOS app requests that failed or got a status from 400 on. Not what it only printed or wrote
  with `NSLog`, nor what a script or a recording answered.
- **With `--json`:** one object with `value`, `console`, `warnings`, `snapshot` and, if it failed, `error` and `sent`.
- **Time limit:** `--timeout` seconds, 60 by default, 0 for none. A script that runs 10 s without an `await` is stopped
  sooner, as the app stands still meanwhile. The app goes on after either.
- **Exit status:** 0 when the script finishes, 1 when it throws, 5 when it ran out of time, 6 when the app exited. The
  error and its `script.js:line:col` go to stderr, below the snapshot, and so do warnings about calls you didn't `await`.
- **`Already sent to the app`** below an error names the last actions that got to the app, also the one that failed if it did. The
  whole script would repeat them. Not what scrolls or hovers, nor what `objc`, `web.evaluate`, `app.clock` and `app.set` did.

## Snapshots

`await app.snapshot({ all = false, diff = false })` returns the screen as text. It lists the accessibility elements on screen, in
reading order, nested under their containers: `navigationBar`, `tabBar`, `toolbar`, `list` (but not SwiftUI's `List`), `table`,
`landmark`, `webView`, `menu`, `popover`, `sheet`, `dialog` (an alert) and a labelled `group`. With `all: true`, it also lists the elements that are off screen. What an alert, sheet or
menu makes unreachable is left out.

Each line reads `eN role "name" value="…" #id states`. An id with spaces is in quotes: `#"Trending Shows"`.

- **Roles:**
  - `button`, `link`, `image`, `heading`, `text`, `textbox`, `searchbox`, `slider`, `tab`, `key`.
  - `switch`, whose value is `on` or `off`.
  - On a web page also `checkbox`, `radio`, `combobox` and `progressbar`.
  - `element`, for anything else.
- **States:** `selected`, `disabled`, `focused`, and `offscreen` (only with `all`).
- **Refs:** a ref names the same element in later snapshots for as long as the element exists. When it is gone, another one only
  takes the ref over if nothing else looks like it (role, name and id, or role and id), in a list only within the same row.
  With `id: \.offset` a row is its number, whatever it shows. On a web page nothing takes a ref over, only the same node keeps it.
  Otherwise `app.ref()` says that it is gone, and a new snapshot has the new refs: of rows that left the screen or that the app
  filled again with `reloadData`, for two.
  What is in the columns of an `NSBrowser` has other refs in each snapshot: find it with a locator.
- **Parts:** the lines indented under an element are other things to tap within it, which the app merged into one
  element: a card and the button on it. `app.ref("e41").getByRole("button")` finds them. A part without a label is named after its accessibility action.
- **Missing:** frames from another site in a web page, and rows of a long list that are far from the screen. The last lines say so for
  what scrolls in the middle of the screen, in a macOS app for the largest part of the key window that scrolls: `(15 more rows below: …)`,
  or `(it scrolls on below, past what is listed: …)` where rows can't be counted. `app.scrollTo(locator)` gets there,
  `app.scrollToEnd()` to the end.
- **Back:** the back button is named after the previous screen or just "Back". Its id is always `BackButton`.
- **Between two pages:** during a transition both can be in the tree, so assert on the destination after navigating.
- **Diff:** with `diff: true`, only the elements that are new (`+`) or different (`~`) since the last snapshot, then
  `no longer on screen: e4 e7-e9`, or `(no change)`. The whole screen, without marks, if that is shorter
  or if elements that stayed have changed their order or their group.

A macOS app has more roles, windows, a menu bar and a mouse that hovers, drags and scrolls: [macos.md](macos.md).

## Locators

A locator is a query. It runs again each time it's used, so it keeps working while the UI re-renders.

| Locator | Finds |
|---|---|
| `app.getByRole(role, { name, exact, selected, disabled })` | Elements with that role and, if given, name and states. |
| `app.getByText(text, { exact })` | Elements whose name matches. |
| `app.getByLabel(text, { exact })` | Controls (anything but `text` and `heading`) whose name matches. |
| `app.getByTestId(id)` | The element with that accessibility identifier, matched exactly, or by a RegExp, or else the only element in a view with it, if nothing in there scrolls. If there is none, the container or view with it that has elements in it, which snapshots don't tell. |
| `app.getByPlaceholder(text, { exact })` | An empty text field, by its placeholder. |
| `app.ref("e12")` | The element a snapshot showed with that ref. |
| `.getByRole(…)` and the others on a locator | What is inside its matches: indented under them in the snapshot. |
| `.first()`, `.last()`, `.nth(i)` | One of the matches, in reading order. `nth(-1)` is the last. |
| `.or(locator)` | What either of the two matches. |
| `.filter({ hasText, hasNotText, has, visible })` | The matches whose name or value, or a container's text, matches `hasText` and not `hasNotText`, with a match of the locator `has` inside them, and optionally only those on or off screen. |

A name (or text) matches as a case-insensitive substring. With `exact: true`, it must match exactly, after whitespace
is collapsed. A RegExp also works.

A container's word is its role: `app.getByRole("sheet").getByText("Saved")`. A container can be searched, read, asserted on, scrolled and
pictured, but not tapped. The rows of an iOS list are none: what belongs to a row follows it.

### Actions

Before acting, an action waits until its element:

- exists,
- is the only match (otherwise it fails at once and lists the matches),
- isn't behind an open menu or popover (behind a menu it fails after a second, unless you gave a `timeout`),
- is on screen (it scrolls the element into view, up to 3 times),
- is enabled,
- has stopped moving, with no page or sheet still coming in or going out,
- and, for a tap, isn't in an animation in which UIKit drops touches,
- nor covered at the point to tap. If it is, the tap goes to another point of the element, or the action scrolls.

It then acts through real touches and keys. On the Mac's clock, `tap`, `click`, `fill`, `type` and `press` wait for input,
page transitions and requests. Animations can still be running. Use `app.waitForIdle()` for a still picture. A snapshot
after an action waits until the picture has stood still for 100 ms, at most 300 ms after the first new frame. Use
`expect(…)` for a result that comes later than the app's first reaction.
A touch into a view that keeps blocking touches, such as one that pulses without `.allowUserInteraction`, fails at the
timeout and says so.
Every action takes `{ timeout }` in ms, for how long it waits for its element. For `tap`, `fill`, `type` and `press` one longer
than the default also counts for how long the app may take to handle the input. The default is 5000, changed with
`app.setDefaultTimeout(ms)`.

| Action | Effect |
|---|---|
| `tap()` | Taps the element's activation point, mostly its middle. For a button on a card that is one element with it, tap the button's own ref from the snapshot. |
| `longPress({ duration = 800 })` | A long press at the same point. |
| `dragTo(locator, { hold = 550, duration = 500, targetPosition })` | Presses until iOS lifts the element, then moves it onto the other one: reorders rows, moves cards. A row takes the target row's place. Both have to fit on the screen. |
| `swipe("left", { duration = 300 })` | Swipes over the element, `"left"` for a row's actions. Also `"right"`, `"up"`, `"down"`. |
| `fill(text)` | Focuses the text field and replaces its text, as one edit. `fill("")` clears it. Sets a slider, a rating, a picker wheel or anything else with the role `slider` to a value as the snapshot shows it: `fill("9")` for `9 of 10`, `fill("70%")`, `fill("October")`. If it can't have that value, the error says which it can. A date or time field of a web page takes what its `value` has: `fill("2027-03-04")`. |
| `type(text)` | Focuses the text field and types at the cursor, one character at a time. `\n` and `\t` press Enter and Tab. |
| `press(key)` | Presses a key, into the element if it's a text field. |
| `scrollIntoView()` | Scrolls until the element is on screen. |
| `scrollToEnd({ edge })` | Scrolls what the element is in, such as a carousel, to its end. |
| `screenshot({ path, scale })` | Saves the part of the element or container that is on screen, after scrolling to it, like `app.screenshot`. |
| `activate()` | Performs the element's accessibility action, as a VoiceOver double tap does. Use it when a tap can't reach the element. It needs no visibility. |
| `action(name)` | Runs one of the element's `actions`, which the app names for VoiceOver: of a row also those of its swipe, as in `actions="Pin, Delete"`. It needs no visibility. What a context menu has isn't among them. |

The on-screen keyboard stays away, as with a hardware one. An app's own input view or accessory view is in the snapshot
and takes taps. A stepper is two buttons ("Count: 3, Increment") that carry the value.

### Playwright's names

These work too: `click`, `textContent`, `innerText`, `inputValue`, `pressSequentially`, `scrollIntoViewIfNeeded`, `clear`,
`boundingBox`, `check`, `uncheck`, `setChecked`, `isChecked`, `isHidden`, `isDisabled`, `allTextContents`,
`page.goBack()`, `page.locator("#identifier")`, `page.locator("text=Save")`, `page.waitForTimeout(ms)`, `page.keyboard.press(key)` and
`page.keyboard.type(text)`. There is no CSS.

### Reading

| Method | Returns |
|---|---|
| `count()`, `isVisible()`, `isEnabled()` | The current state, without waiting. |
| `all()` | A locator for each current match: `nth(0)`, `nth(1)`, … |
| `info()` | The element's record (see below). Waits for the element to exist. |
| `text()`, `value()` | The element's name and value, as strings (`""` when there's none). A container's text is the names in it. Waits for the element to exist. |
| `waitFor({ state, timeout })` | Waits for `state`, which is `"visible"` (the default), `"hidden"`, `"attached"` or `"detached"`. |

### Element records

`info()` and `app.ax.elements()` return records:

```
{ ref, role, name, value, id,
  traits,                         // UIAccessibilityTraits names: ["button", "selected", …]
  selected, disabled, focused,    // booleans
  frame, visibleFrame,            // { x, y, width, height } in screen points; visibleFrame is the part on screen
  visible,                        // on screen at all
  tapPoint,                       // { x, y }: the activation point; tap() may choose a better one
  groups,                         // the containers it is in, outermost first: [{ kind, name, ref, frame, visibleFrame }]
  actions,                        // names for action(name); only in info()
  parts }                         // records of the other things to tap within it, if any
```

## Assertions

`expect(locator)` returns matchers that retry until they hold or the timeout passes. They throw on failure, and the
error shows what was expected and what was found.

- **Matchers:** `toBeVisible()`, `toBeHidden()`, `toBeEnabled()`, `toBeDisabled()`, `toBeSelected()`,
  `toBeChecked()`, `toBeAttached()`, `toBeFocused()`, `toHaveText(t)` (name, or a container's text), `toContainText(t)`, `toHaveValue(v)`, `toHaveCount(n)`.
- **Matching:** `t` and `v` match exactly after whitespace is collapsed, or as a RegExp.
- **Negating:** `.not` negates any matcher: `await expect(loc).not.toBeVisible()`. It still needs the element, but for `toBeVisible`, `toBeAttached` and `toHaveCount`.
- **Timeout:** the last argument can be `{ timeout }`, as in `toHaveText("Done", { timeout: 10000 })`.
- **Strictness:** every matcher except `toBeHidden` and `toHaveCount` needs exactly one match.

`expect(value)` on anything that isn't a locator checks once, without awaiting. Its matchers are `toBe`, `toEqual`
(JSON-equal), `toContain`, `toMatch(re)`, `toHaveLength(n)`, `toBeTruthy`, `toBeFalsy`, `toBeNull`, `toBeDefined`,
`toBeUndefined`, `toBeCloseTo(n)`, `toBeGreaterThan(n)`, `toBeLessThan(n)` and the two `…OrEqual(n)`.

`expect.poll(f, { timeout, intervals, message })` has the same matchers and calls `f` until they hold, instead of a loop
with `sleep`: `await expect.poll(() => app.getByRole("row").count()).toBeGreaterThan(3)`. If `f` throws, it ends at once.

## The rest of `app`

| | |
|---|---|
| `app.tap(x, y)`, `app.longPress(x, y, { duration })` | A touch at screen points. |
| `app.scrollTo(locator, { edge })` | Scrolls until the element is on screen, also a row of a long list that doesn't exist yet. |
| `app.swipe(x0, y0, x1, y1, { duration = 300 })` | A one-finger drag. Drag upwards to scroll down. More points, `x2, y2, …`, lead the finger on without lifting it: to pull a list and let it back, or to draw. `duration` is from each point to the next. |
| `app.scrollToEnd({ edge = "bottom", timeout = 10000 })` | Scrolls what is in the middle of the screen to its end, with all that loads on the way. `edge` can be `"top"`, `"left"` or `"right"`. Returns false if it still moves away or loads by then; a request that has run for 10 s no longer counts as loading. |
| `{ settle: false }` for a touch | Returns when the finger is up, without waiting for the UI: to tap while a list still scrolls, `sleep(ms)` in between, or for a double tap, twice `app.tap(x, y, { settle: false })`. |
| `app.type(text)` | Types into whatever text input has keyboard focus. |
| `app.press(key)` | Presses a key on whatever has keyboard focus. |
| `await app.set({ appearance: "dark" })` | Switches what `skyroom set` does; `"default"` undoes one. Returns a sentence if the app doesn't turn to the `orientation`. `locale` and `layout-direction` start the app again, which ends the script, so make them a call of their own. |
| `app.settings()` | What is set, as an object. |
| `app.waitForIdle({ quiet = 100, timeout = 2000 })` | Waits until no frame has been drawn, and no request it can see been under way, for `quiet` ms. Returns false if that didn't happen within `timeout`, as on a screen that never stands still. |
| `await app.screenshot({ path, clip, scale })` | Saves the screen, or the part `clip: { x, y, width, height }` of it in points, as a PNG once it has settled. `scale: 1` makes a pixel a point. A relative path starts at the folder where `skyroom` runs. |
| `await app.audit()` | What is surely wrong on the screen, an array of lines with locators: [look.md](look.md). |
| `app.screen()` | `{ width, height, scale }`, in points. |
| `app.setDefaultTimeout(ms)` | Sets the timeout for actions, `waitFor` and `expect`. |
| `await app.ax.elements({ all })` | The elements as records, on screen only unless `all` is set. |
| `await app.ax.at(x, y)` | The elements at a point, covered ones too, the smallest first, each with `locator`: the code that finds it, and in a macOS app `font`. To tell which one is seen, compare them with the front layer of `skyroom inspect <app> --at x,y`. Without a point: all on the screen, in reading order. |
| `await app.ax.tree({ all })` | The raw accessibility tree with class names. `all` includes containers. |
| `app.views()` | The view hierarchy as indented text, with class names and frames. |

## Time

`app.clock` needs an app launched with `--clock` or `--date`. A span is ms, `"mm:ss"` or `"hh:mm:ss"`; a date is a `Date`,
ms since 1970 or a string.

| | |
|---|---|
| `app.clock.now()`, `app.clock.rate()` | The app's date, and how fast its time passes: 0 on a manual clock. |
| `await app.clock.runFor(span)` | Lets that much time pass. Every timer fires on its way. |
| `await app.clock.fastForward(span)` | Jumps ahead. Timers that came due fire once. |
| `await app.clock.setFixedTime(date)` | `Date` stands still there; timers go on. |
| `await app.clock.setSystemTime(date)` | Changes the date. Time goes on from it. |
| `app.clock.pause()`, `app.clock.resume(rate = 1)` | Makes the clock manual, or lets it run. |
| `app.clock.timers(within = 60000)` | What is due within that span: `{ in, repeats, owner, function }`. |

On a manual clock `sleep`, timeouts and every wait count the app's time. With `--clock jump` too, but a timeout is up only
after as much real time.

## Network

These see the app's `URLSession` requests, not web views, WebSockets, background sessions, Network.framework or a library with sockets of
its own, such as .NET's `HttpClient`. Actions and snapshots don't wait for those: `await expect(…)` what they bring to the screen.

| | |
|---|---|
| `app.route(pattern, response)` | Answers matching requests with `{ status, headers, contentType, body, json, base64 }`. |
| `app.route(pattern, (route, request) => …)` | Decides about each: `route.fulfill(response)`, `route.abort(reason)`, `route.continue()`, `route.fallback()` (the next route that matches). |
| `route.fetch({ url, method, headers, postData })` | The real answer, also with `--replay`: `status()`, `ok()`, `url()`, `headers()`, `text()`, `json()`. `route.fulfill({ response, …changes })` passes it on. The options change the request. Rejects if it fails; uncaught, the app gets the same error. |
| `app.unroute(pattern?)` | Removes the pattern's routes, or all. |
| `app.network.requests(pattern?)` | The requests since the launch: `{ method, url, status, error, from, ms }`. `from` is `network`, `cache`, `recording`, `route` or `none` (offline). One on its way has no `from` yet. |
| `app.network.setOffline(offline)` | Airplane Mode, on or off. Web views, WebSockets, `NWPathMonitor` and `waitsForConnectivity` follow it too. A `URLSession` request to `localhost` fails too, but sockets and web views still reach it. |
| `app.network.setConditions({ latency, bytesPerSecond })` | Delays each response by `latency` ms and slows it down. `null`: neither. |

- **Pattern:** a glob (`**/v1/*`), a RegExp or a function of the URL. The newest route that matches is asked.
- **`request`:** `{ method, url, headers, body }`.
- **`abort` reasons:** `failed`, `timedout`, `internetdisconnected`, `namenotresolved`, `connectionrefused`,
  `connectionreset`, `certificate`, `aborted`, or an `NSURLError` code.

- **Offline with a route, `--record` or `--replay`:** every request fails at once, also one that would wait for the network.

## URLs the app opens

A link that leaves the app opens nothing here. It is noted, and the app goes to the background as on a device.

| | |
|---|---|
| `app.openedURLs(pattern?)` | The URLs so far: `{ url, opened }`. `opened` is false if no app takes it, such as `tel:` in the Simulator. |
| `await app.waitForOpenedURL(pattern?, { timeout })` | The next one, for a tap before or after the call. Each is given once. |

```js
await app.getByRole("link", { name: "Privacy Policy" }).tap();
expect((await app.waitForOpenedURL()).url).toBe("https://example.com/privacy");
```

## `system` and `web`

`system` does what iOS does to an app. Each resolves once the app has handled it.

| | |
|---|---|
| `system.openURL(url)` | A URL of the app's own scheme, or a universal link. |
| `system.background()`, `foreground()`, `lock()`, `unlock()`, `memoryWarning()` | From a script the app isn't suspended until the script ends. |
| `system.push(payload, { tap, action, text })` | A push. `tap` opens it, `action` chooses one of its buttons, `text` replies. |
| `system.notifications()` | `{ permission, badge, pending, delivered }` |
| `system.tapNotification(id, { action, text })`, `deliverNotification(id)` | Opens one (default: the latest), or has a scheduled one arrive now. |
| `system.privacy(action, service)` | `grant`, `revoke` or `reset`. Without arguments, how the permissions are. |
| `system.setLocation({ latitude, longitude })` | Also `{ route: [places], speed }`, in m/s. Without a place, the location is unknown. |
| `system.widgets({ kind, directory, family, limit, dark })` | The app's widgets; with a `directory` (absolute), each entry of their timelines drawn into a PNG there. |
| `system.intents()`, `system.performIntent(name, parameters)` | The app's App Intents; perform one as Shortcuts would, for `{ value, dialog }`. An entity is given by its id, by a text that finds only it, or as returned. |
| `system.intentOptions(name, parameter, text?)` | What the picker of a parameter shows, or finds for a text: `[{ value, title, subtitle }]`. |
| `system.backgroundTasks()`, `system.runBackgroundTask(id, { expireAfter })` | The requests the app has submitted to `BGTaskScheduler`; run one now, for `{ success, expired, seconds }`. |
| `system.store(action, value)` | Test purchases: `'use', '/path/Products.storekit'` once, then `'buy', product`, `refund`, `expire`, `renew`, `approve`, `decline`, `clear`, `'fail', 'on'` or `'cancel'` (also of `AppStore.sync()`), `'ask-to-buy', 'on'`, `off`. Returns `{ products, transactions }`. |
| `system.icloud(action, account)` | `'sign-in', 'ada'` or `'sign-out'`: profiles signed in to one account share `NSUbiquitousKeyValueStore`. Returns `{ account }`. |
| `system.addMedia(path, …)` | Images, videos and vCards (absolute paths) into the photo library and the contacts. |

`springboard` has the locators and `snapshot()` of `app`, for what iOS shows around an app launched with
`--set springboard=on`: permission alerts, banners, the Home Screen with widgets, Live Activities, the Lock Screen.

The locators and `snapshot()` of `app` also work on a web page, in Safari's screen and a web sign-in too. An element's identifier there is
its `data-testid`, `data-test-id` or `id`, and `getByTestId` finds it by its `id`, or else by its test ID. The `id` of a `<p>` or `<output>` is that of its text.
The test ID of a `<div>` or `<span>` is that of the only element in it, or of the field beside its label, unless that has its own. Around more it finds nothing. `web` reads the page in
front and runs JavaScript in it. A selector is CSS, or `text=Sign in`.

| | |
|---|---|
| `web.waitFor(selector)`, `web.text(selector)` | They wait for the element, but don't reach into an `<iframe>`. `app` does if it is of the same site. |
| `web.evaluate(code or function, ...args)` | Runs in the page. |
| `web.url()`, `web.title()` | |

## Keys

`press()` takes Playwright's key names, optionally with modifiers joined by `+`, for example `"Meta+a"` or
`"Shift+Tab"`.

- **Keys:**
  - letters `a`–`z` and digits `0`–`9`
  - `Enter`, `Escape`, `Backspace`, `Delete`, `Tab`, `Space`
  - `ArrowUp`, `ArrowDown`, `ArrowLeft`, `ArrowRight`, `Home`, `End`, `PageUp`, `PageDown`
  - `F1`–`F12`
  - the punctuation keys `-` `=` `[` `]` `\` `;` `'` `,` `.` `/` and `` ` ``
- **Modifiers:** `Shift`, `Control`, `Alt` (or `Option`), and `Meta` (or `Command`, `ControlOrMeta`), which is ⌘.

To type text, use `fill`, `type` or `app.type`. They take any characters and put them in as the keyboard would, in
order, without key presses. Use `press` for keys; keys are mapped as on a US keyboard.

## Objective-C

| | |
|---|---|
| `objc.send(target, "selector:with:", ...args)` | Sends a message. `target` is an object from an earlier call or a class name. An Objective-C exception is thrown in the script. |
| `objc.class(name)` | Returns a class. |
| `objc.describe(object)` | Returns the object's `-description`. |
| `objc.methods(className, filter?)` | Lists the methods the class itself defines, not its superclasses, as `"+classMethod"` or `"-instanceMethod"`. `filter` keeps those containing it. |
| `objc.classes(filter)` | Lists loaded classes whose name contains `filter`. |

These convert in both directions:

- NSString, NSNumber, NSArray and NSDictionary become JS strings, numbers, arrays and objects.
- BOOL becomes a boolean.
- CGPoint, CGSize and CGRect become `{ x, y }`, `{ width, height }` and `{ x, y, width, height }`. As an argument they need every field.
- Any other struct of doubles is an array of its fields in order, nested as it is: a CLLocationCoordinate2D `[latitude, longitude]`, an MKCoordinateRegion `[[latitude, longitude], [latitudeDelta, longitudeDelta]]`.
- A selector is passed as a string.

Other objects come back as opaque wrappers that you can pass to later calls. Swift code is reachable only through
`@objc` members and `NSObject` subclasses.

```js
const app_ = objc.send("UIApplication", "sharedApplication");
const scene = objc.send(objc.send(app_, "connectedScenes"), "anyObject");   // a UIWindowScene
objc.describe(scene);
objc.methods("UIViewController", "present");
```

## Script basics

- A script is the body of an async function. A one-expression script's value is that expression's value; a longer
  script needs `return`.
- It runs on the app's main thread, so it can touch UIKit directly. The app runs only while the script awaits.
- All scripts in one launch share a JavaScript context, so `globalThis` persists between them. Each script gets its
  own `console`.
- Several scripts can run at once. They interleave at their awaits. One in a call that doesn't return, such as `runModal`,
  holds up the others until it times out.
