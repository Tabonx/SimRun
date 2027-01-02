# macOS apps

SkyRoom runs the macOS build of an app where nobody sees it, also while the Mac is locked. Its clicks, keys and clipboard are its own.
So you need no `open`, `screencapture`, AppleScript or `CGEvent`, which all act on the user's screen.

```bash
skyroom build build -scheme MyApp -destination 'platform=macOS' -derivedDataPath build/DerivedData
skyroom run --detach --headless --mute --reload -p my-task build/DerivedData/Build/Products/Debug/MyApp.app
skyroom eval MyApp -p my-task --snapshot 'await app.press("Meta+,")'      # opens Settings
skyroom reload MyApp -p my-task                                           # after an edit: build.md
```

- **Leave out `--clock` and `--device`.** They are for iOS apps, and so are all settings
  but the appearance. The error says so.
- **A relaunch** keeps the data, but not the screen: go back to it. `skyroom state` goes back to saved data: [repeat.md](repeat.md).
- **What the app doesn't get:** an iCloud account, permissions, its extensions, sound. Everything it asks of these fails at once.
  So does saving an earlier version of a document (`NSFileVersion`).
  Distributed notifications (`DistributedNotificationCenter`) never arrive, not even its own, and nothing says so.
  Darwin notifications with the app's own names stay in its profile: `notifyutil -p` from outside doesn't reach it.
- **Data:** a new profile starts empty, never with the user's data.

## In a script

- The windows are the outermost containers, front to back: `window "Title" (key, 760x472 at 70,0):`, with the size and place only if there
  are several. A `sheet`, `dialog` (an alert) or `popover` is nested in its window.
- **With several windows,** a locator finds matches in all of them, front to back. `app.getByRole("window", { name: "Inbox" })` is one, and
  `.getByRole("button")` on it searches only there. It has `screenshot({ path })`, `tap()`, `close()` and `resize({ width, height })`.
  All but `close` and `resize`, like an action on an element in it, bring the window to the front, which closes a popover of another one. A size the app doesn't allow is an error with the one it took.
- Coordinates, also of `clip`, begin at the upper left corner of the rectangle around all windows. `app.screen()` is its size.
- More roles: `checkbox`, `radio`, `combobox`, `spinbutton`, `progressbar`, `disclosure`, `row`, `columnheader`, `menuitem`, `tooltip`.
- `help="New file"` is the text of an element's tooltip, also in `info()`. The snapshot leaves out one that is the name.
- A `row` is named after its texts. They aren't elements in it, unless they have different identifiers: a single one is the row's. Its other controls are: `app.getByRole("row", { name: "Letter" }).getByRole("checkbox")`. Only visible rows are listed: `table (20 of 500 rows):`.
- `eval --video` and `--sheet` film what a screenshot shows: all windows, menus, popovers and tooltips, and the script's pointer. Windows open and close at once,
  without macOS's animation.
- `app.snapshot({ menuBar: true })` lists the menu bar instead: `menuitem "Send" shortcut=Meta+Shift+S disabled`.
  `app.getByRole("menuitem")` finds the items of an open menu or, if none is open, of the menu bar. `tap()` on one of the menu bar,
  also in a submenu, needs no menu opened first.
- `menubar:` at the end of a snapshot has the app's own items in the right of the menu bar (`MenuBarExtra`, `NSStatusItem`), each a `button`.
  `tap()` opens its menu, window or popover. An icon has the name macOS gives its symbol: "Settings" for `gear`. The items are in no picture.
- `click({ button: "right" })` opens a context menu. `click` also takes `modifiers: ["Shift"]` and `clickCount`, and there is `dblclick()`.
- `press` takes the shortcuts of the menus, and those the app registers for the whole Mac (`RegisterEventHotKey`): `app.press("Meta+N")`. A key that nothing in the app takes is an error, but for `Escape` and on a web page.
- `fill` sets a slider, a stepper and a date (`fill("2027-01-02 13:45")`) too. A pop-up button opens a menu: tap it, then its item.
- A web page is in the snapshot below `webView "Title":`, and locators, `fill` and `tap` work on it. `web.evaluate(…)` runs JavaScript in the one in
  front. A click returns before the page has loaded what comes next: use `expect(…)`. `scrollToEnd()` doesn't scroll a page, `app.mouse.wheel` does.
- `hover({ position })` moves the pointer over an element. What appears only then is there for the next action. A tooltip comes after 1 to 2 seconds: `getByRole("tooltip", { name: "Text" })`.
- `dragTo(locator, { sourcePosition, targetPosition })` drags from element to element, `app.swipe(x0, y0, x1, y1)` from point to point: a
  divider, the edge of a column, a drawing, a window by its title bar. They also drop: a row at another place in its list, or in another list.
  A drop that nothing takes, or outside of the app's windows, is an error, and so is a locator's `swipe()`.
- `scrollTo(locator)` and `scrollToEnd()` scroll. Where they don't, as in a canvas, `app.mouse.wheel(dx, dy)` does after a `hover()`: down with
  a positive `dy`. `app.mouse.move(x, y)` goes to a point.
- A file panel is a small `dialog` or `sheet` without files. `skyroom pick MyApp -p my-task` says what it takes, with a path it chooses that
  (a save panel takes a folder or a path), and `--cancel` closes it. `run --pick <file or folder>` answers every one. The app may then also
  change the other files in the folder of the file, so give it a copy.
- An action that would act on the rest of the Mac fails, such as "Hide Others". A link is in `app.openedURLs()`.

## Sizes, light and dark

```bash
skyroom set MyApp -p my-task appearance=dark      # or run --set appearance=dark; without it the app starts as the user's Mac looks
skyroom capture -o /tmp/my-task/before --size 800x600 --size 1200x800 --set appearance=light,dark -f states.js -p my-task path/to/MyApp.app
skyroom capture -o /tmp/my-task/after --against /tmp/my-task/before …the same…
```

`skyroom inspect MyApp -p my-task --at 200,300` says how large the views there are, in which colors and with what contrast, and which font a
text has: [look.md](look.md). Of some texts the font is `unknown`, as of a SwiftUI button or heading, and `app.views()` works only in iOS apps.

`capture` takes a picture of each state, size and appearance, and says what a change to the UI has changed: [look.md](look.md). Its `-p` starts
each run with a copy of that profile's data.

## Tests

`skyroom test` runs XCTest, Swift Testing and UI tests hidden, as [test.md](test.md) says:

```bash
skyroom build build-for-testing -scheme MyApp -destination 'platform=macOS' -derivedDataPath build/DerivedData &&
  skyroom test -j 4 build/DerivedData/Build/Products/*.xctestrun
```

- **UI tests** can use the mouse, the trackpad, the keyboard, all menus and take screenshots. A drop outside of the app's windows, minimizing a window, showing a
  file in Finder and a second app at the same time fail with an error. `MenuBarExtra` and what is in a web page aren't found. A row far down in a `List` has no place
  yet: swipe to it before the click. `xcodebuild test` runs the rest on the user's screen, with the user's mouse and keyboard, so ask first.
- **UI tests see other names than a snapshot,** those of macOS. A SwiftUI `Table` or `List` is one of `app.outlines`, with `outlineRows`:
  click a text in a row, `app.outlines.staticTexts["Lunch"]`. A text field in a `Form` has no name, so give it an
  `.accessibilityIdentifier("…")`. `print(app.windows.firstMatch.debugDescription)` in a test shows the rest, with `skyroom test -v --only`.
- **Files:** the tests can't change the project, so a missing reference image isn't recorded. In Documents, Desktop, Downloads or iCloud
  Drive they can't read it either, and tests built there run only from an `.xctestrun` file.
- **`--clock`, `--replay` and `--window`** don't work.
