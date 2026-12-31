# macOS apps

SkyRoom runs the macOS build of an app where nobody sees it, also while the Mac is locked. Its clicks, keys and clipboard are its own.
So you need no `open`, `screencapture`, AppleScript or `CGEvent`, which all act on the user's screen.

```bash
skyroom build build -scheme MyApp -destination 'platform=macOS' -derivedDataPath build/DerivedData
skyroom run --detach --headless --mute -p my-task build/DerivedData/Build/Products/Debug/MyApp.app
skyroom eval MyApp -p my-task --snapshot 'await app.press("Meta+,")'      # opens Settings
skyroom build && skyroom relaunch MyApp -p my-task                        # after an edit
```

- **Leave out `--clock` and `--device`.** They are for iOS apps, and so are `skyroom reload`, `inspect`, `eval --video`, and all
  settings but the appearance. The error says so.
- **A relaunch** keeps the data, but not the screen: go back to it.
- **What the app doesn't get:** an iCloud account, permissions, its extensions, sound. Everything it asks of these fails at once.
- **Data:** a new profile starts empty, never with the user's data.

## In a script

- The windows are the outermost containers, front to back: `window "Title" (key, 760x472 at 70,0):`, with the size and place only if there
  are several. A `sheet`, `dialog` (an alert) or `popover` is nested in its window.
- **With several windows,** a locator finds matches in all of them, front to back. `app.getByRole("window", { name: "Inbox" })` is one, and
  `.getByRole("button")` on it searches only there. It has `screenshot({ path })`, `tap()`, `close()` and `resize({ width, height })`.
  All but `close` and `resize`, like an action on an element in it, bring the window to the front, which closes a popover of another one. A size the app doesn't allow is an error with the one it took.
- Coordinates, also of `clip`, begin at the upper left corner of the rectangle around all windows. `app.screen()` is its size.
- More roles: `checkbox`, `radio`, `combobox`, `spinbutton`, `progressbar`, `disclosure`, `row`, `columnheader`, `menuitem`.
- A `row` is named after its texts, and its other controls are inside it: `app.getByRole("row", { name: "Letter" }).getByRole("checkbox")`. Only visible rows are listed: `table (20 of 500 rows):`.
- `app.snapshot({ menuBar: true })` lists the menu bar instead: `menuitem "Send" shortcut=Meta+Shift+S disabled`.
  `app.getByRole("menuitem")` finds the items of an open menu or, if none is open, of the menu bar. `tap()` on one of the menu bar,
  also in a submenu, needs no menu opened first.
- `click({ button: "right" })` opens a context menu. `click` also takes `modifiers: ["Shift"]` and `clickCount`, and there is `dblclick()`.
- `press` takes the shortcuts of the menus: `app.press("Meta+N")`. A key that nothing in the app takes is an error, but for `Escape`.
- `fill` sets a slider, a stepper and a date (`fill("2027-01-02 13:45")`) too. A pop-up button opens a menu: tap it, then its item.
- `scrollTo(locator)` and `scrollToEnd()` scroll. There are no swipes, drags or hovering.
- An action that asks for a file panel fails, as does one that would act on the rest of the Mac, such as "Hide Others". The icon of an app
  in the menu bar (`MenuBarExtra`) can't be opened. A link is in `app.openedURLs()`.

## Sizes, light and dark

```bash
skyroom set MyApp -p my-task appearance=dark      # or run --set appearance=dark; without it the app looks as the user's Mac does
skyroom capture -o /tmp/my-task/before --size 800x600 --size 1200x800 --set appearance=light,dark -f states.js -p my-task path/to/MyApp.app
skyroom capture -o /tmp/my-task/after --against /tmp/my-task/before …the same…
```

`capture` takes a picture of each state, size and appearance, and says what a change to the UI has changed: [look.md](look.md). Its `-p` starts
each run with a copy of that profile's data.

## The log

`skyroom logs` has what the app prints, among lines such as `Connection invalid` from services of macOS that it doesn't get. They are no bugs of
the app. What it writes with `Logger` is in the Mac's log, by the pid that `skyroom list` shows:

```bash
/usr/bin/log show --last 5m --info --style compact --predicate 'processID == 1234 AND subsystem == "com.example.myapp"'
```

Values are `<private>` there and the level debug is missing. [launch.md](launch.md) says how to launch the app to get both.

## Tests

`skyroom test` runs XCTest and Swift Testing tests hidden, in the app or without one, as [test.md](test.md) says:

```bash
skyroom build build-for-testing -scheme MyApp -destination 'platform=macOS' -derivedDataPath build/DerivedData &&
  skyroom test -j 4 --skip MyAppUITests build/DerivedData/Build/Products/*.xctestrun
```

- **UI tests** don't run. `xcodebuild test` runs them on the user's screen, with the user's mouse and keyboard, so ask first.
- **Files:** the tests can't change the project, so a missing reference image isn't recorded. In Documents, Desktop, Downloads or iCloud
  Drive they can't read it either, and tests built there run only from an `.xctestrun` file.
- **`--clock`, `--replay`, `--window`** and exit tests (`#expect(processExitsWith:)`) don't work.
