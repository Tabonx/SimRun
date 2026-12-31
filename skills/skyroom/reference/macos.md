# macOS apps

SkyRoom runs the macOS build of an app where nobody sees it, also while the Mac is locked. Its clicks, keys and clipboard are its own.
So you need no `open`, `screencapture`, AppleScript or `CGEvent`, which all act on the user's screen.

```bash
skyroom build build -scheme MyApp -destination 'platform=macOS' -derivedDataPath build/DerivedData
skyroom run --detach --headless --mute -p my-task build/DerivedData/Build/Products/Debug/MyApp.app
skyroom eval MyApp -p my-task --snapshot 'await app.press("Meta+,")'      # opens Settings
skyroom build && skyroom relaunch MyApp -p my-task                        # after an edit
```

- **Leave out `--clock`, `--set`, `--device` and `--wait-for`.** They are for iOS apps, and so are `skyroom set`, `capture`,
  `reload`, `inspect`, `test` and `eval --video`. The error says so.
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

`skyroom screenshot` takes all windows in one picture. This takes each window alone, in two sizes and appearances. A
window that refuses a size is taken at the size it has:

```bash
mkdir -p /tmp/my-task && cat > /tmp/my-task/looks.js <<'EOF'
const windows = await app.getByRole("window").count();
for (let i = 1; i <= windows; i++) {
  await app.getByRole("window").last().tap();   // the last one comes to the front
  const window = app.getByRole("window").first();
  for (const look of ["Aqua", "DarkAqua"]) {
    objc.send(objc.send("NSApplication", "sharedApplication"), "setAppearance:", objc.send("NSAppearance", "appearanceNamed:", `NSAppearanceName${look}`));
    for (const width of [800, 1200]) {
      await window.resize({ width, height: 700 }).catch(e => console.log(`${e}`));   // the size is fixed, or too small for the app
      await app.screenshot({ path: `/tmp/my-task/${i}-${look}-${width}.png`, scale: 1, clip: await window.boundingBox() });
    }
  }
}
EOF
skyroom eval MyApp -p my-task -f /tmp/my-task/looks.js && skyroom sheet --height 440 -o /tmp/my-task/looks.png /tmp/my-task/*Aqua-*.png
```

The appearance stays until the app is relaunched.

## The log

`skyroom logs` has what the app prints, among lines such as `Connection invalid` from services of macOS that it doesn't get. They are no bugs of
the app. What it writes with `Logger` is in the Mac's log, by the pid that `skyroom list` shows:

```bash
/usr/bin/log show --last 5m --info --style compact --predicate 'processID == 1234 AND subsystem == "com.example.myapp"'
```

Values are `<private>` there and the level debug is missing. [launch.md](launch.md) says how to launch the app to get both.

## Tests

Run them with `xcodebuild test`. With a host app they open it on the user's screen, and UI tests take the mouse and the keyboard, so ask first.
