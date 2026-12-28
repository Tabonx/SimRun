# Many pictures at once

```sh
simrun capture -o shots -d "iPhone 17 Pro" -d "iPad mini (A20 Pro)" --set appearance=light,dark MyApp.app
simrun capture -o shots -f states.js --set text-size=large,accessibility3 MyApp.app
simrun capture -o after -f states.js --against shots MyApp.app       # what a change did
```

Each state is taken on each device with each combination of the settings that have several values. `--set` with one value
goes for all. The folder gets `<state>-<device>-<values>.png`, naming only what varies, the text of each screen
(`app.snapshot()`, without refs) in a `.txt`, and `sheet.png` with all of them, or `sheet-1.png` and so on.
Two states whose file names would be the same, or differ only in case, are an error before anything is written,
as are names that a sheet or the extra picture of a failed or changed state could take: `Sheet 2`, or `login failed`
beside `login`.

Open `simrun-capture.html` in the output folder to browse the shots. Keep it with the PNGs when moving the folder.
With `--against`, Changes shows changed and new shots first. Failed shows the errors and any pictures taken at failure.
Use the arrow keys to move through the selected list. Hold Space to see Before in place of After.
Text changes appear below the picture even when the pixels match. If the screen sizes differ, the page shows
only the current picture and lists both sizes. The earlier folder can go away.

`--json` includes the absolute path as `page` when the page was written. If the earlier folder is missing,
the command exits with status 2 before writing anything. A page write failure leaves the capture result and exit status unchanged.

## States

Without `-f` there is one state, the first screen. The file is JavaScript whose value is an object, or JSON:

```js
const openMenu = () => app.getByRole('button', { name: 'More' }).tap();   // for any state
({
  home: {},
  about: { openURL: 'myapp://about', waitFor: 'Version' },
  menu: openMenu,
  empty: { args: ['-demo', 'empty'], set: { locale: 'ar_EG' }, run: async () => { await openMenu() } },
})
```

| Field | |
|---|---|
| `args` | arguments of the app, after those of the command |
| `openURL` | launch it with this URL |
| `waitFor` | a text or a locator that has to be on screen, as `run --wait-for` |
| `set` | settings, below those of the command |
| `run` | a [script](scripting.md): a function, or its source |

simrun evaluates the file to learn the states, where there is no `app`. The app then evaluates it again, so a `run` can use
what stands around it.

## Each picture

- It is of a launch of its own, headless and muted, with no data. `-p <profile>` starts each with a copy of that profile's
  data. The other options of `simrun run` go for all of them: `--replay`, `--date`, `--seed` and `--clock manual` keep
  what an app shows the same from day to day. `--record` isn't one of them, not with
  `--replay` either: record a single run, then replay it here.
- The status bar says 9:41.
- It is taken once the screen has stood still for 300 ms. One that never does is taken after 10 s, and the output says so.
- `-j` run at once, by default half as many as the Mac has cores, 8 at most.
- When a state fails there is `<state>-failed.png`, the screen at that moment.
- The apps and their profiles are gone afterwards. When the capture is killed, the apps end with it, and SimRun deletes the
  `capture-…` profiles once they have been unused for a week, or `simrun profiles delete MyApp 'capture-*'` does at once.
  It leaves those of a capture that still runs, and says so with exit status 1.

## --against

A picture is compared with the one of the same name in that folder: the lines of text that are gone (`-`) and new (`+`),
then the pictures, as [`simrun diff`](cli.md#screenshots) does: the clock and a caret don't count. Where they differ,
`<state>-diff.png` has before, after, and after with the changes in red.
A state that differs or fails is taken once more, from the same data as the first time,
as an image may just have come late. If that data can't be copied, the first picture stays and the output says why.
A state that ran out of time isn't taken again.

The exit status is 1 if a state failed or differs. `--json` has all of it.

The 14 main screens of a large app take 20 s with `-j 8` and 31 s with `-j 4`, on a Mac with 15 cores that was busy with other work.
