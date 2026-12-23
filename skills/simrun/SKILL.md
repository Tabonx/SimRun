---
name: simrun
description: Run iOS Simulator apps on the Mac with SimRun and drive them from the command line. Launch an app, read its screen as text, tap, type, scroll and assert with a Playwright-like JavaScript API (`simrun eval`), take screenshots, and call into Objective-C inside the app. Use when building, testing, verifying or debugging the UI of an iOS app, reproducing a UI bug, or automating a flow in an app, on a Mac where SimRun is installed.
---

# Driving iOS apps with SimRun

SimRun runs an app built for the iOS Simulator as a plain Mac process, with no Simulator.app and no device.
`simrun eval` runs JavaScript inside it, with an API modeled on Playwright's.

If `simrun` isn't on `PATH`, use `/Applications/SimRun.app/Contents/Helpers/simrun`, or `build/bin/simrun` in a SimRun
checkout. If you have SimRun's MCP tools (`launch`, `snapshot`, `tap`, …), use them for the same steps.

## The loop

```bash
xcodebuild -scheme MyApp -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData build
simrun run --detach --headless --mute build/DerivedData/Build/Products/Debug-iphonesimulator/MyApp.app
simrun eval MyApp 'app.snapshot()'
simrun eval MyApp --snapshot 'await app.getByRole("button", { name: "Sign In" }).tap()'
simrun eval MyApp 'await expect(app.getByText("Welcome")).toBeVisible()'
simrun relaunch MyApp       # after a rebuild
simrun quit MyApp           # when you are done
```

- **`run --detach` returns when the app is usable.** Don't poll or sleep. `--wait-for "Welcome"` also waits for an
  element: a text or a locator. If the app can't start or crashes, the error says why, where, and shows the end of its log.
- **`--headless` keeps the app off the user's screen,** with a clipboard of its own. Leave it and `--mute` out only when
  the user wants to watch.
- **Commands take the app's** name, bundle ID or pid. `simrun list` shows what runs. Other apps there may be the user's or
  another agent's.
- **`simrun logs MyApp`** shows the app's stdout and stderr, also after it has exited, and then why it did. For `NSLog` and
  `os_log`, launch it with `OS_ACTIVITY_DT_MODE=1` in the environment.
- **`--json`** works with every command. Exit statuses: 0 done, 1 script failed, 2 wrong arguments, 3 SimRun isn't running,
  4 no such app, 5 timed out, 6 the app exited or crashed, 7 it couldn't be started.

Launch options:

- Arguments after the app's path are the app's. It gets your shell's environment.
- `-p <profile>` gives it a separate data container. A new name starts with no data. Two copies of one app need two
  profiles, so pick a name of your own when other agents may run the same app, and pass `-p` to the other commands too.
- `-d "iPhone SE (3rd generation)"` picks the device. `simrun devices` lists them.

## Snapshots

```
- navigationBar:
  - button "Showcase" [ref=e34] id="BackButton"
  - heading "Keyboard" [ref=e35]
- textbox [ref=e22] value="Type something…"
- switch "Wi-Fi" [ref=e40] value="on"
(2 more off screen: app.snapshot({ all: true }) lists them)
```

These are the accessibility elements on screen, in reading order: role, name (what VoiceOver reads), value, identifier
and states. The first look in each launch takes 4–8 s while accessibility loads, later ones milliseconds.

## Scripts

- **A script is the body of an async function.** One expression is its own value; anything longer needs `return`.
- **Await every action and assertion.** The script goes on without those you don't, and `eval` warns about them.
- **For more than one line,** use a quoted heredoc (`simrun eval MyApp <<'EOF'`) or `-f flow.js`.
- **Don't sleep.** Actions wait for their element and for the UI to settle. To wait for something else, use `expect(…)`
  or `locator.waitFor()`.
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

- `tap()` instead of `click()`. To check a switch, tap it and `expect(sw).toHaveValue("on")`.
- Text fields are `textbox` or `searchbox` and usually have no name. An empty one has its placeholder as value:
  `getByRole("textbox").filter({ hasText: "Email" })`. Else use an identifier or `.nth(i)`.
- `fill()` replaces the text, `type()` types at the cursor. There is no on-screen keyboard.
- A stepper is two buttons ("Count: 3, Increment") that carry the value. Values are strings.

## When the snapshot isn't enough

- `simrun screenshot MyApp -o /tmp/screen.png`, for layout, colors and images.
- `app.tap(x, y)` and `app.swipe(x0, y0, x1, y1)`, in points; `app.screen()` has the size. Swipe up to scroll down.
- `simrun inspect MyApp` prints every layer with its view, frame, colors and corner radius. `--set <id>
  'backgroundColor=[1,0,0,1]'` changes one live, to try a fix before editing code.
- `app.views()` prints the view hierarchy.
- `objc.send(target, "selector:", …args)` calls into the app, for example
  `objc.send(objc.send("NSUserDefaults", "standardUserDefaults"), "setBool:forKey:", true, "hasSeenOnboarding")`.

## What iOS does to an app

```bash
simrun openurl MyApp 'myapp://item/42'      # also universal links; launches an app that has exited
simrun background MyApp                     # suspends it; foreground, lock, unlock, memory-warning
echo '{"aps":{"alert":"Hi"}}' | simrun push MyApp - --tap
simrun notifications MyApp                  # what is scheduled and has arrived; no banner is drawn
simrun privacy MyApp revoke camera          # apps that ask are allowed, unless revoked
simrun location MyApp set 50.0875,14.4213   # for all apps; start <place> <place>… moves along a route
simrun widgets MyApp -o widgets --family small   # draws its widgets' timelines into PNGs; without -o lists them
simrun intent MyApp OrderCake size=large    # performs an App Intent, prints its result; simrun intents lists them
simrun background-tasks MyApp run com.me.sync   # runs a BGTaskScheduler request now; without run lists them
simrun store MyApp use Products.storekit    # the app sells its products, without dialogs; then buy, refund, fail on
simrun addmedia MyApp cat.heic ann.vcf      # into the photo library and the contacts, which start empty
```

A web page (a `WKWebView`, Safari's screen or a web sign-in) isn't in the snapshot. `web.snapshot()` reads it,
`web.fill("#email", "me@example.com")` and `web.click("text=Sign in")` act on it.

## Files, microphone, camera

- **File pickers** show as a blank sheet. After the tap that opens one, `simrun pick MyApp` says what it takes,
  `simrun pick MyApp /tmp/photo.jpg` answers it (a save picker takes a folder or a path), `--cancel` closes it.
  `run --pick <file or folder>` answers every one.
- **Microphone and camera:** launch with `--mic speech.m4a` or `--camera qr.png`. With files, macOS asks the user for no
  permission. The audio plays from its start each time the app starts recording.

## Limits

- The app must use scenes: a SwiftUI `App`, or a UIKit app with a `UIScene` configuration.
- Portrait only.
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
