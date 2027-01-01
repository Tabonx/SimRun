<p align="center"><img src="docs/images/icon.png" width="128" alt=""></p>
<h1 align="center">SkyRoom</h1>
<p align="center">Runs iOS and macOS apps for your coding agent</p>

![iOS apps run without the Simulator. An agent reads the screen as text, taps an element and checks the result. Mac apps run hidden. Tests run, edits are loaded into the running app, and one app is shown in several looks at once](docs/images/screenshot.png)

SkyRoom runs iOS apps on your Mac without the Simulator, and macOS apps without showing them. It is made for coding agents. They build an app, use it, test it and load their next edit into it, all from the command line, while you keep using your Mac.

## What it does

- **Runs iOS apps without the Simulator.** An app is a plain Mac process, with UIKit and SwiftUI from the iOS runtime. On an Apple silicon MacBook Pro a mid-sized app is on screen 0.4 s after it is launched again, and 0.8 s after a new build.
- **Runs macOS apps hidden.** They have [data, a pasteboard and a mouse of their own](skills/skyroom/reference/macos.md), so an agent never takes over yours.
- **Controls them.** An agent reads the screen as text, then taps, types, scrolls and checks the result with [a JavaScript API](skills/skyroom/reference/api.md) much like Playwright's.
- **Tests them.** It runs [XCTest, Swift Testing and UI tests](skills/skyroom/reference/test.md) without a booted simulator.
- **Builds and reloads.** From the second build on, it takes [a fraction of `xcodebuild`'s time](skills/skyroom/reference/build.md). An edited Swift file goes into the running app, which keeps its screen and state.
- **Shows what changed.** It [takes pictures](skills/skyroom/reference/look.md) of many screens, devices, text sizes and appearances at once and compares them with an earlier run. It films animations too.
- **Plays the rest of the phone.** It sends [push notifications, links and locations](skills/skyroom/reference/ios.md), sets permissions, draws widgets, performs App Intents and makes test purchases.
- **Repeats a run.** An iOS app can get the same [date, random numbers and network responses](skills/skyroom/reference/repeat.md) every time.
- **Runs many at once.** With `-p <name>` each run has data of its own, so several agents, or several copies of an app, work side by side.

SkyRoom is experimental. Before you ship, check your app in the Simulator and on a device too.

## Install

You need a Mac with Apple silicon and Xcode, for iOS apps with an iOS Simulator runtime. System Integrity Protection can stay on. The checks run on macOS 27.3 with Xcode 27.3 and the runtimes iOS 27.3 and 26.5. Older ones may work.

```sh
git clone https://github.com/Tabonx/SkyRoom.git
cd SkyRoom
tools/publish
```

There are no releases to download. `tools/publish` builds SkyRoom, puts it into `~/.local/share/skyroom` and links `~/.local/bin/skyroom`, which has to be on your `PATH`. It also links the [skill](skills/skyroom/SKILL.md) that teaches Claude Code, Codex and Gemini to use SkyRoom, if you have them. Then ask your agent to check its work in the app.

Run only apps you trust. An iOS app can read and write the same files as you, unless you start it with [`--sandbox`](docs/reference.md#sandbox), and what it stores in the keychain isn't encrypted.

## How an agent uses it

```sh
skyroom build build -scheme MyApp -destination 'generic/platform=iOS Simulator' ARCHS=arm64 -derivedDataPath build/DerivedData
skyroom run --detach --headless --mute --reload build/DerivedData/Build/Products/Debug-iphonesimulator/MyApp.app

skyroom eval MyApp 'app.snapshot()'                                                       # look
skyroom eval MyApp --snapshot 'await app.getByRole("button", { name: "Sign In" }).tap()'  # act, and see the result
skyroom eval MyApp 'await expect(app.getByText("Welcome")).toBeVisible()'                 # check

skyroom reload MyApp                                                                      # after an edit
skyroom quit MyApp
```

For a macOS app the destination is `platform=macOS` and the build is in `Products/Debug`. The rest stays the same.

`skyroom help` lists all commands, `skyroom help <command>` their options.

## Look for yourself

`open ~/.local/share/skyroom/current/SkyRoom.app` shows everything that runs, also what agents run. Drag an iOS app that you have built for the Simulator onto the window, or press ⌘N to pick one of Xcode's builds. **Run With…** asks for the device, the iOS version, the data to start with and more.

The mouse is a finger, and the trackpad scrolls, pinches and rotates. In the app's window, View ▸ Show Inspector has the conditions it runs under, such as text size and location, its [layers](docs/inspect.md), its data and its log. To show a place to a coding agent, choose View ▸ Mark for Agent (⌥⌘A) and drag a box over it or click an element: the clipboard then has your note, a picture, the elements there and the run, for you to paste.

## What doesn't work

- Builds from the App Store, because they are encrypted. Development and ad hoc builds for a device do run.
- Apps without scenes (`UIScene` or a SwiftUI `App`), if they are linked with the SDK of iOS 27 or later.
- App extensions other than widgets.
- Drag and drop between two apps, or between an app and the Mac.
- Showing a macOS app on your screen. It always runs hidden, and you see it only in pictures and films.

The [reference](docs/reference.md#known-gaps) lists the smaller gaps.

## Build it from a checkout

`make` builds `build/SkyRoom.app` and the command line tool `build/bin/skyroom`. This is another app, SkyRoom Dev, with settings and data of its own, and it doesn't replace the installed one. `make showcase` builds a sample app, `build/apps/Showcase.app`, which needs a runtime of iOS 26 or later.

## More

- [Architecture](docs/architecture.md): how SkyRoom works and where to find what in the source.
- [Reference](docs/reference.md): exit statuses, JSON, environment variables.
- [Checks](docs/checks.md): how to test a change.

Originally forked from [unixzii/SimRun](https://github.com/unixzii/SimRun), which is a different program by now.

[MIT License](LICENSE)
