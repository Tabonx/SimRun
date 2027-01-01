---
name: skyroom
description: Run iOS Simulator apps and native macOS apps on the Mac with SkyRoom, out of the user's sight, and drive them from the command line. Launch an app, read its screen as text, tap, type, scroll and assert with a Playwright-like JavaScript API (`skyroom eval`), take screenshots, capture many states, devices and appearances at once and compare them with an earlier run (`skyroom capture`), build in a fraction of xcodebuild's time (`skyroom build`), reload edited Swift code without a relaunch (`skyroom reload`), call into Objective-C inside the app, and run the project's XCTest, Swift Testing and UI tests (`skyroom test`). Use when building, testing, verifying or debugging the UI of an iOS or macOS app (SwiftUI, UIKit or AppKit), taking a screenshot of its windows, reproducing a UI bug, or automating a flow in an app, on a Mac where SkyRoom is installed.
---

# Driving iOS and macOS apps with SkyRoom

SkyRoom runs an app built for the iOS Simulator as a plain Mac process, with no Simulator.app and no device.
It runs a macOS app too, without showing it. **For a macOS app, read [reference/macos.md](reference/macos.md) first:** it is built,
launched and looked at in other ways.
`skyroom eval` runs JavaScript inside it, with an API modeled on Playwright's.

```bash
skyroom run --detach --headless --mute --clock jump Debug-iphonesimulator/MyApp.app       # returns when it is usable
skyroom eval MyApp 'app.snapshot()'                                                       # look
skyroom eval MyApp --snapshot 'await app.getByRole("button", { name: "Sign In" }).tap()'  # act, and see the result
skyroom eval MyApp 'await expect(app.getByText("Welcome")).toBeVisible()'                 # check
skyroom quit MyApp                                                                        # when you are done
```

- **`--snapshot` prints the screen after the script.** Don't add `app.snapshot()` to it or call it again.
- **Actions wait by themselves:** before, for their element, and after, for page transitions and requests. Don't sleep.
  Taps and typing can return during an animation. A result that comes later than the app's first reaction needs
  `expect(…)`, a still picture `app.waitForIdle()`.
- **`--clock jump` skips the time in which the app only waits,** animations above all. Leave it out to judge an animation,
  and when the app waits for a web page's script, a WebSocket or Network.framework: its own timeouts may be up early.
  If the app reports a timeout, try without it before you call that a bug.
- **Do several steps in one script** when you know them: fill two fields, tap, look once. Don't act on elements of a
  screen you haven't seen, and don't hide a failure with `.catch()`.
- **All agents on this Mac share one SkyRoom.** `skyroom list` shows what runs. Leave apps alone that you neither started nor
  were given. `-p my-task`, with a name of your own and in every command, gives the app its own data.
  `skyroom profiles delete MyApp my-task` deletes it.
- **`--headless`** keeps the app off the user's screen. Leave it and `--mute` out only when they want to watch.
- **If `skyroom` isn't on `PATH`,** it is `~/.local/bin/skyroom`. Never use one built in a checkout, it may be old.

## Read the next file when you

| | |
|---|---|
| launch with other options, on another device, or it fails, crashes or you need its log | [reference/launch.md](reference/launch.md) |
| build the app, or edited its code: `skyroom build`, `skyroom reload` | [reference/build.md](reference/build.md) |
| run the project's unit or UI tests, or save a flow as a test: `skyroom test` | [reference/test.md](reference/test.md) |
| need a screenshot, an animation (also slowed down or instant), a layer's color, the view hierarchy, or many states, devices and appearances before and after a change: `skyroom capture` | [reference/look.md](reference/look.md) |
| need the same run twice, a fixed date, no network, a stubbed response, the requests an app made, or data saved earlier or in the Simulator | [reference/repeat.md](reference/repeat.md) |
| need a link, push, permission alert, location, widget, Live Activity, App Intent, share sheet, purchase, iCloud, web page, file picker, photos, contacts, camera, microphone, background, lock, on-screen keyboard, status bar, dark mode, text size, rotation or language | [reference/ios.md](reference/ios.md) |
| look for a function, option or matcher, or call Objective-C | [reference/api.md](reference/api.md) |

They are in `$(skyroom skill path)/reference`.

## Snapshots

```
navigationBar:
  e34 button "Back" #BackButton
  e35 heading "Keyboard"
e22 textbox value="Type something…"
e40 switch "Wi-Fi" value="on"
e41 button "Mark as done, Buy milk" #todo.3
  e42 element "Show Details"
(2 more off screen: app.snapshot({ all: true }) lists them)
```

These are the accessibility elements on screen, in reading order: ref, role, name (what VoiceOver reads), value,
`#identifier` and states. `selected` is a state (`toBeSelected()`), not a value. An element keeps its ref in later snapshots.

- **What is indented under a line** is inside it: `app.getByRole("dialog").getByRole("button", { name: "OK" })`. Under an element of an
  iOS app only this finds it, or `app.ref("e42")`.
- **An alert, sheet or menu** hides what is behind it. `app.press("Escape")` closes a menu or a popover.
- **Off screen** is no obstacle: actions scroll to their element. A far row of a long list may not exist yet:
  `await app.scrollTo(app.getByText("Row 90"))`.
- **`app.snapshot({ diff: true })`** prints only what changed since the last one, for a long screen you still have.

## Acting

Find an element by, in order, `app.getByTestId("id")`, `app.getByRole("button", { name: "Save" })`,
`app.getByText("Saved")`, or `app.ref("e12")` while exploring. Names match as a case-insensitive substring,
and a SwiftUI button's often includes its subtitle.

- **Actions:** `tap()`, `fill("text")`, `type("text")`, `press("Enter")`, `longPress()`, `swipe("left")`, `dragTo(other)`.
- **Text fields** usually have no name, and an empty one shows its placeholder as its value:
  `app.getByPlaceholder("Email")`, `app.getByRole("textbox").nth(1)`. A search field is a `searchbox`.
- **Sliders, ratings, picker wheels:** `fill("9")`, with a value as the snapshot shows it.
- **Switches:** `check()`, `uncheck()`. A stepper is two buttons ("Count: 3, Increment").
- **Back:** `app.getByTestId("BackButton").tap()`, whatever its name is.
- **Points:** `app.tap(x, y)`, `app.swipe(x0, y0, x1, y1)`; swipe up to scroll down. `app.scrollToEnd()` goes to the end.
- **Check** with `await expect(locator).toBeVisible()`, `.toHaveText(…)`, `.toHaveValue("on")`, `.toHaveCount(2)`. They wait too.
  Other values: `await expect.poll(() => app.getByRole("row").count()).toBeGreaterThan(3)`, not a loop with `sleep`.
- **Playwright's names work** (`page`, `click`, `inputValue`), but there is no CSS.

A script is the body of an async function: `await` each call, and `return` a value unless the script is one expression.
Quote longer ones as a heredoc (`skyroom eval MyApp <<'EOF'`) or use `-f flow.js`.

## When it fails

| Error | What to do |
|---|---|
| `matches 3 elements` | `{ exact: true }`, `.filter({ hasText: "…" })`, `.first()`, `.nth(1)`, or a ref from the list. |
| `no element matches` | The error lists what is there: another page, another name, or it is still loading (`{ timeout: 20000 }`). |
| `behind an open menu` | `app.press("Escape")` first. |
| `is covered by` | Close or scroll away what covers it, or `activate()`. |
| `is disabled` | The app wants something else first. |
| `can't be "3"` | The slider's steps skip it. The error names the nearest values. |
| `was not awaited` | Add `await`. |
| exit status 4, or 6 | The app isn't running, or it crashed: `skyroom crash MyApp`, `skyroom logs MyApp`. |

If an element is hard to find and you may change the app, give it an `.accessibilityIdentifier("…")`.
