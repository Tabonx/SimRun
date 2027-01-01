# Seeing it: screenshots, animations, layers, many states at once

- `skyroom screenshot MyApp --scale 1 -o /tmp/screen.png`, for layout, colors and images. A pixel is where `app.tap(x, y)`
  taps. For detail leave `--scale` out and take a part with `--clip x,y,width,height`, in points. It waits until nothing
  moves, so don't sleep before it. In a script, between steps: `await app.screenshot({ path: "/tmp/after-tap.png" })`,
  or of one part `await app.getByRole("dialog").screenshot({ path: "/tmp/alert.png" })`.
- `skyroom diff before.png after.png` says whether two screenshots show the same, and where not. It ignores the status bar, a
  caret and rendering noise.
- `skyroom sheet -o /tmp/both.png before=a.png after=b.png` puts pictures into one, to look at them together: side by side, in a
  new row when the next doesn't fit, as with wide ones.
  `--clip` takes the same part of each, in their pixels, and `--height` enlarges it, or makes
  many pictures small enough for one file of 2000x2000 pixels.
- `skyroom eval MyApp --sheet /tmp/push.png 'await app.getByText("Details").tap()'`, to judge an animation: up to 24 frames
  of what moved, each with its time. `--video push.mp4` films it. Both show where the script touches or clicks. Launch an iOS app with `--clock manual` to get every frame.
- `skyroom set MyApp animations=0.1` makes animations ten times slower while timers and the network keep their time, to film
  a short motion in detail, or to touch what moves with `app.tap(x, y, { settle: false })`. Waiting keeps its limits:
  after a tap that opens a page, wait with `await locator.waitFor({ timeout: 20000 })`.
  `animations=instant` makes pushes and alerts two to three times quicker in a running app, not sheets. For pictures or
  a flow, launching with `--clock jump` saves more. `animations=default` ends it. The app's own `CAAnimation`s keep their speed.
- `app.tap(x, y)` and `app.swipe(x0, y0, x1, y1)`, in points; `app.screen()` has the size. Swipe up to scroll down. `app.scrollToEnd()` goes
  to the end of a list.
- `skyroom inspect MyApp` prints every layer with its view, frame, colors and corner radius. `--set <id>
  'backgroundColor=[1,0,0,1]'` changes one live, to try a fix before editing code. `--at 200,300` lists the layers
  at a point, the front one first, then the elements there with their locators, the smallest first. Some may be covered: the one
  that is seen usually has about the front layer's frame (`screen=`), or holds it.
- `inspect --at` on a text or a symbol adds its contrast: `seen=#DDDDDD on #1E1E1E contrast=12.2`, measured in the
  screenshot, so with all effects, or says why it is unknown. The spacing between two things is the difference of their `screen=`.
- `await app.audit()` lists what is surely wrong on the screen, in macOS apps too: a control without a name, a text with a contrast under 2.5,
  a control whose one-line title is cut with "…", and a UIKit button that takes touches in less than 28x28 points. Call it after a change to the
  UI, also in dark mode, with a large text size and in other languages. **`[]` doesn't prove that the screen is right:** what it can't measure for
  sure, such as a text on a picture, it leaves out.
- `app.views()` prints the view hierarchy.
- `objc.send(target, "selector:", …args)` calls into the app, for example
  `objc.send(objc.send("NSUserDefaults", "standardUserDefaults"), "setBool:forKey:", true, "hasSeenOnboarding")`.

## Many states, devices and appearances: `skyroom capture`

`skyroom capture` takes a picture of each combination at once, puts them side by side in one image, and says what differs
from an earlier capture. Before and after a change to the UI:

```bash
cat > /tmp/states.js <<'EOF'
({
  home: {},
  about: { openURL: "myapp://about", waitFor: "Version" },
  menu: { args: ["-demo"], run: async () => { await app.getByRole("button", { name: "More" }).tap() } },
})
EOF
skyroom capture -o /tmp/before -f /tmp/states.js -d "iPhone SE (3rd generation)" -d "iPhone 17 Pro" \
  --set appearance=light,dark --set text-size=large,accessibility3 path/to/MyApp.app
skyroom capture -o /tmp/after --against /tmp/before …the same…
```

Link the person to `skyroom-capture.html` in the output folder (`page` in `--json`) when written.
It opens offline beside the PNGs. Arrows step through changes and holding Space shows the earlier picture.

Look at `/tmp/after/sheet.png` (many pictures: `sheet-1.png` and so on). The output lists the texts and the places that
changed, with a picture of each. With `--against` it exits 1 if anything changed,
also what you meant to change. Without `-f` it takes the first screen. Each picture has a run of its own, which starts with
no data. `-p signed-in` starts it with a copy of what that profile has, so leave out a name that is new. `--only 'menu*'`
takes some. `--replay` keeps online content the same.

After a change to the app's icon, `--icons` takes the primary and the alternate icons as the Home Screen shows them, each in the
default, dark, clear and tinted look:

```bash
skyroom capture --icons -o /tmp/icons-before path/to/MyApp.app
skyroom capture --icons -o /tmp/icons --against /tmp/icons-before path/to/MyApp.app   # says which look of which icon changed
```
