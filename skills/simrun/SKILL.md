---
name: simrun
description: Run iOS Simulator apps on the Mac with SimRun and drive them from the command line. Launch an app, read its screen as text, tap, type, scroll and assert with a Playwright-like JavaScript API (`simrun eval`), take screenshots, capture many states, devices and appearances at once and compare them with an earlier run (`simrun capture`), build in a fraction of xcodebuild's time (`simrun build`), reload edited Swift code without a relaunch (`simrun reload`), call into Objective-C inside the app, and run the project's XCTest, Swift Testing and UI tests (`simrun test`). Use when building, testing, verifying or debugging the UI of an iOS app, reproducing a UI bug, or automating a flow in an app, on a Mac where SimRun is installed.
---

# Driving iOS apps with SimRun

SimRun runs an app built for the iOS Simulator as a plain Mac process, with no Simulator.app and no device.
`simrun eval` runs JavaScript inside it, with an API modeled on Playwright's.

If `simrun` isn't on `PATH`, use `~/.local/bin/simrun` or `/Applications/SimRun.app/Contents/Helpers/simrun`. Don't use a
build in a SimRun checkout, it may be old: `simrun status` shows which SimRun you have. If you have SimRun's MCP tools (`launch`, `snapshot`, `tap`, …), use them for the same steps.

## The loop

```bash
simrun build build -scheme MyApp -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData
simrun run --detach --headless --mute --reload build/DerivedData/Build/Products/Debug-iphonesimulator/MyApp.app
simrun eval MyApp 'app.snapshot()'
simrun eval MyApp --snapshot 'await app.getByRole("button", { name: "Sign In" }).tap()'
simrun eval MyApp 'await expect(app.getByText("Welcome")).toBeVisible()'
simrun reload MyApp         # after an edit
simrun quit MyApp           # when you are done
```

- **`run --detach` returns when the app is usable.** Don't poll or sleep. `--wait-for "Welcome"` also waits for an
  element: a text or a locator. If the app can't start or crashes, the error says why, where, and shows the end of its log.
- **`--headless` keeps the app off the user's screen,** with a clipboard of its own. Leave it and `--mute` out only when
  the user wants to watch: the window then opens behind theirs. They can open any run's window themselves, so don't relaunch
  an app for that; `simrun show MyApp` opens it. A person can take an app over in its window and use it while you do. Your commands
  still work, but the screen may not be as you left it.
- **Commands take the app's** name, bundle ID, path or pid. `simrun list` shows what runs. Other apps there may be the user's or
  another agent's. `simrun list --all` adds other SimRuns and booted simulators, with who started them and from where.
  `simrun hub` opens the overview by checkout. Ended shows the latest 50 runs across servers, crashes first.
  A run that ended with its server has no recorded end time.
- **`simrun logs MyApp`** shows the app's stdout and stderr, also after it has exited, and then why it did. For `NSLog` and
  `os_log`, launch it with `OS_ACTIVITY_DT_MODE=1` in the environment.
- **`simrun crash MyApp`** says again why it crashed last, with the backtrace.
- **`--json`** works with every command. Exit statuses: 0 done, 1 script failed, 2 wrong arguments, 3 SimRun isn't running,
  4 no such app, 5 timed out, 6 the app exited or crashed, 7 it couldn't be started, 8 the change needs a relaunch.

Launch options:

- Arguments after the app's path are the app's. It gets your shell's environment.
- `-p <profile>` gives it data of its own: files, preferences, app groups and keychain. A new name starts with no data.
  All agents on this Mac share one SimRun, so always pick a name of your own, and pass `-p` to the other commands too,
  anywhere in them. It is deleted after a week without use, or by `simrun profiles delete MyApp 'my-*'`.
- `--while $$` in a script of yours quits the app when the script ends, also when it is killed.
- `-d "iPhone SE (3rd generation)"` picks the device. `simrun devices` lists them.
- A copy of a Debug app still loads its Swift packages from the build it was copied from. To run an older copy, start it
  with `DYLD_FRAMEWORK_PATH=/full/path/to/copy/MyApp.app/Frameworks simrun run …`.
- `--sandbox` keeps the app out of the Mac's files, `/tmp` too. Use it for code you don't trust.

## After an edit

`simrun reload MyApp` compiles the Swift files that changed and puts them into the running app in a second or two. The app
stays on its screen with its state. It needs a Debug build whose build directory is still there, and `run --reload` for
views that were added or removed.

- **Build with `simrun build`** and `xcodebuild`'s arguments. The first build is `xcodebuild`'s, the next ones take a
  fraction of its time. Later `simrun build` alone is enough. It prints errors and warnings only.
- **A change that can't be reloaded** (a stored property in a model, an asset, a string catalog) is then built, and the app
  starts again. The output says why. Go back to your screen in the app.
- **Status 1:** the code doesn't compile. **Status 8:** the change needs a build, and the app isn't from `simrun build`.
- **Reloading doesn't replace the build.** Run `simrun build` and the tests before you call the change done.
- **A new file in a new folder** has to be named once: `simrun reload MyApp Sources/New/View.swift Sources/Edited.swift`.

## Runs that repeat

For screenshots to compare, a flaky test, or a screen that depends on the date:

```bash
simrun state save MyApp start                                         # its data, to begin each run with
simrun run --detach --headless --mute --record flow.har MyApp.app     # once, online; drive it through the flow
simrun quit MyApp
simrun state restore MyApp start
simrun run --detach --headless --mute --clock manual --date 2026-01-31T09:30 --time-zone UTC \
  --seed 1 --replay flow.har MyApp.app
```

- **`--clock manual`** stops the app's time while no script waits. Animations take no time of yours, and equal steps give
  equal pixels. `await app.clock.runFor("05:00")` lets five minutes pass. `--date` alone only sets the date.
- **`--clock jump`** is for speed instead: the app runs as usual, but time in which a script and the app only wait is
  skipped. `simrun test --clock jump` does it for UI tests.
- **`--replay`** answers HTTP requests from the recording and keeps the app offline. A recording has no credentials, but
  it has the response bodies: don't commit one with personal data. `--record` with the same file adds what is missing.
- **Which requests did it make?** `app.network.requests()` lists them, in any app.
- **Stub a response:** `app.route("**/v1/profile", { json: { name: "Ada" } })`, or fail it:
  `app.route("**/v1/**", route => route.abort())`. `--network slow` makes them slow.
- **Change a real response:** `app.route("**/v1/profile", async route => { const response = await route.fetch(); const json =
  await response.json(); json.name = "Ada"; await route.fulfill({ response, json }); })`
- **Offline:** `app.network.setOffline(true)` is Airplane Mode, also for `NWPathMonitor` and web views, and `false` ends
  it. `--network offline` launches the app so.
- **`simrun state restore MyApp start --relaunch`** goes back to a saved point, such as signed in, in seconds. It
  replaces the profile's data.
- **`simrun state import com.example.MyApp start booted`** takes over the data the app has in a simulator (or its UDID).
- Something still differs? A web view keeps real time.

## Snapshots

```
navigationBar:
  e34 button "Back" #BackButton
  e35 heading "Keyboard"
e22 textbox value="Type something…"
e40 switch "Wi-Fi" value="on"
e41 button "Mark as watched, Episode 3" #watch.3
  e42 element "Show Episode Details"
(2 more off screen: app.snapshot({ all: true }) lists them)
```

These are the accessibility elements on screen, in reading order: ref, role, name (what VoiceOver reads), value,
`#identifier` and states. An element keeps its ref in later snapshots.

- **A line indented under an element** is something else to tap within it: `e41` marks the episode, `e42` opens it. Only
  `app.ref()` finds these.
- **An alert, sheet or menu** hides what is behind it, in the snapshot as for the user.
- **The back button** is named after the previous screen or just "Back". `app.getByTestId("BackButton")` finds it either way.
- **`app.snapshot({ diff: true })`** prints only what changed since the last snapshot: `+` new, `~` different, and the refs
  that are gone.
- **Missing:** frames from another site in a web page, and rows of a long list that are far from the screen:
  `await app.scrollTo(app.getByText("Row 90"))` gets there, `app.scrollToEnd()` to the end.

## Scripts

- **A script is the body of an async function.** One expression is its own value; anything longer needs `return`.
- **Await every action and assertion.** The script goes on without those you don't, and `eval` warns about them.
- **For more than one line,** use a quoted heredoc (`simrun eval MyApp <<'EOF'`) or `-f flow.js`.
- **Don't sleep.** Actions wait for their element, page transitions and requests. Taps and typing can finish during an
  animation. Use `expect(…)` or `locator.waitFor()` for a specific result. `app.waitForIdle()` waits for a still picture
  and gives `false` if the screen keeps changing.
- **After navigating,** assert on the destination. During a transition both pages can be in the tree.
- **A script ends after 60 s** (`--timeout`), or after 10 s in which it doesn't await, as it blocks the app meanwhile. The
  app goes on.
- `globalThis` stays between the scripts of one launch.

## Locators

Prefer, in this order: `app.getByTestId("id")`, `app.getByRole("button", { name: "Save" })`, `app.getByText("Saved")`,
and `app.ref("e12")` for exploring.

- Names match as a case-insensitive substring. SwiftUI buttons often include their subtitle in the name.
- An action on several matches fails and lists them. Narrow it down with `{ exact: true }`, `.filter({ hasText })`,
  `.first()` or `.nth(i)`.
- If an element is hard to target and the app is yours to change, give it an `.accessibilityIdentifier("…")`.

What differs from Playwright:

- Its names work (`page`, `click`, `check`, `inputValue`, `waitForTimeout` and more), but there is no CSS and no `getBy…` on a
  locator.
- `tap()` goes to the part of the element that does what its name says, around what covers it.
- `row.dragTo(otherRow)` presses until iOS lifts the row, then moves it. `row.swipe("left")` opens a row's actions.
- Text fields are `textbox` or `searchbox` and usually have no name. An empty one shows its placeholder as
  its value: find it with `getByPlaceholder("Email")`, else use an identifier or `.nth(i)`.
- `fill()` replaces the text, `type()` types at the cursor. The on-screen keyboard stays away, as with a hardware one. An
  app's own input view or accessory view is in the snapshot and takes taps.
- A stepper is two buttons ("Count: 3, Increment") that carry the value. Values are strings.

## When the snapshot isn't enough

- `simrun screenshot MyApp --scale 1 -o /tmp/screen.png`, for layout, colors and images. A pixel is where `app.tap(x, y)`
  taps, leave `--scale` out for detail. It waits until nothing moves, so don't sleep before it. In a script, between
  steps: `await app.screenshot({ path: "/tmp/after-tap.png" })`.
- `simrun diff before.png after.png` says whether two screenshots show the same, and where not. It ignores the status bar, a
  caret and rendering noise.
- `simrun eval MyApp --sheet /tmp/push.png 'await app.getByText("Details").tap()'`, to judge an animation: up to 24 frames
  of what moved, each with its time. `--video push.mp4` films it. Launch with `--clock manual` to get every frame.
- `app.tap(x, y)` and `app.swipe(x0, y0, x1, y1)`, in points; `app.screen()` has the size. Swipe up to scroll down. `app.scrollToEnd()` goes
  to the end of a list.
- `simrun inspect MyApp` prints every layer with its view, frame, colors and corner radius. `--set <id>
  'backgroundColor=[1,0,0,1]'` changes one live, to try a fix before editing code.
- `app.views()` prints the view hierarchy.
- `objc.send(target, "selector:", …args)` calls into the app, for example
  `objc.send(objc.send("NSUserDefaults", "standardUserDefaults"), "setBool:forKey:", true, "hasSeenOnboarding")`.

## Many states, devices and appearances

`simrun capture` takes a picture of each combination at once, puts them side by side in one image, and says what differs
from an earlier capture. Before and after a change to the UI:

```bash
cat > /tmp/states.js <<'EOF'
({
  home: {},
  about: { openURL: "myapp://about", waitFor: "Version" },
  menu: { args: ["-demo"], run: async () => { await app.getByRole("button", { name: "More" }).tap() } },
})
EOF
simrun capture -o /tmp/before -f /tmp/states.js -d "iPhone SE (3rd generation)" -d "iPhone 17 Pro" \
  --set appearance=light,dark --set text-size=large,accessibility3 path/to/MyApp.app
simrun capture -o /tmp/after --against /tmp/before …the same…
```

Link the person to `simrun-capture.html` in the output folder (`page` in `--json`) when written.
It opens offline beside the PNGs. Arrows step through changes and holding Space shows the earlier picture.

Look at `/tmp/after/sheet.png` (many pictures: `sheet-1.png` and so on). The output lists the texts and the places that
changed, with a picture of each. Without `-f` it takes the first screen. Each state starts with no data, or with a copy of what
a profile has (`-p signed-in`). `--only 'menu*'` takes some. `--replay` keeps online content the same.

## What iOS does to an app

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
simrun store MyApp use Products.storekit    # the app sells its products, without dialogs; then buy, refund, fail on | cancel (also of AppStore.sync). Per profile, also while it is closed; relaunch a running app after `use`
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
```

The page of a `WKWebView` is in the snapshot like the rest of the screen, and `getByRole` finds what is in it. With CSS
selectors, and for Safari's screen or a web sign-in, there is `web`: `web.snapshot()` reads the page,
`web.fill("#email", "me@example.com")` and `web.click("text=Sign in")` act on it.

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

- A wrong key lists them all: contrast, motion, bold text, `voiceover=on` (the app takes VoiceOver for running), `layout-direction=rtl` and more.
- `run --set <key>=<value>` starts the app with one. The next launch has the defaults again, except when the user relaunches it in its window. They can also change all of this there: `simrun set MyApp` prints what is set now.
- The app turns only if it supports the orientation. After turning, points are those of the turned screen.

## Running the project's tests

`simrun test` runs XCTest, Swift Testing and UI tests without a booted simulator or a window:

```bash
simrun build build-for-testing -scheme MyApp -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData &&
  simrun test build/DerivedData/Build/Products/*.xctestrun   # after a failed build it would run the old one
simrun test --only MyAppTests/LoginTests --only OtherTests/testOne build/DerivedData/Build/Products/*.xctestrun
```

- Only `build-for-testing` makes an `.xctestrun`. After another build, unit tests run from the app:
  `simrun test …/MyApp.app/PlugIns/MyAppTests.xctest`.
- It exits 1 if a test fails, and prints the failure's file and line, or what the app printed before a crash.
- `-v` also shows what passing tests print, between the lines "Test Case … started" and "passed". It is long, so narrow it
  with `--only`. With `--json` it goes to stderr.
- Give your run its own profile (`-p`) when other agents may be running tests too.
- `-j 4` divides a target's tests among four processes. `--list` lists the tests, `--json` prints a line for each result.
- `--attachments <folder>` keeps the screenshots and files the tests attach.
- `--sandbox` keeps the tests and the app out of the Mac's files, as with `simrun run`. Use it for code you don't trust.
- UI tests can answer permission alerts, tap banners and use the Home Screen through `com.apple.springboard`, but not
  the apps of iOS. Key names on the on-screen keyboard are lowercase.

## Limits

- The app must use scenes: a SwiftUI `App`, or a UIKit app with a `UIScene` configuration.
- A watchOS app built for `generic/platform=watchOS Simulator` runs too. `app.crown(delta)` turns its Digital Crown. Its
  text fields can't be typed into. `run --with-watch-app` runs an iPhone app together with its Watch app.

## Saving a flow as a test

Save it as a `.js` file in the repository and run it with `simrun eval MyApp -f flows/sign-in.js`; it fails at the first
step that does. Start from a new profile, or write steps that work from any state.

```js
const step = async (name, f) => { const t = Date.now(); await f(); console.log(`ok  ${name} (${Date.now() - t} ms)`); };

await step('sign in', async () => {
  await app.getByTestId("email").fill("me@example.com");
  await app.getByRole("button", { name: "Sign In" }).tap();
  await expect(app.getByRole("heading", { name: "Inbox" })).toBeVisible({ timeout: 10000 });
});
```

[reference/api.md](reference/api.md) lists every function, option and matcher.
