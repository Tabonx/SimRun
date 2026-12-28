# SimRun

SimRun runs iPhone and iPad apps on a Mac, each in a window of its own or in the background, where a script or a coding agent drives them.

It takes the `.app` that Xcode builds for the iOS Simulator and starts it as a Mac process, with UIKit and SwiftUI from the iOS runtime. No device boots and Simulator.app stays closed. On an Apple silicon MacBook Pro a mid-sized app is on screen 0.4 s after it is launched again, and 0.8 s after a new build.

![An app in its window, next to SimRun's page about it](docs/images/screenshot.png)

SimRun is experimental. Before you ship, check your app in the Simulator and on a device too.

## Build

You need a Mac with Apple silicon and Xcode with an iOS Simulator runtime. System Integrity Protection can stay on. The checks run on macOS 27.3 with Xcode 27.3 and the runtimes iOS 27.3 and 26.5. Older ones may work.

```sh
make
make showcase
```

`make` builds `build/SimRun.app` and the command line tool `build/bin/simrun`. `make showcase` builds the sample app of the examples below, which needs a runtime of iOS 26 or later.

There are no releases to download. This is a fork of [unixzii/SimRun](https://github.com/unixzii/SimRun), whose releases are a different program by now.

Run only apps you trust. An app can read and write the same files as you, unless you start it with [`--sandbox`](docs/reference.md#sandbox), and what it stores in the keychain isn't encrypted.

## Run an app in a window

```sh
open build/SimRun.app
```

Drag `build/apps/Showcase.app` onto the window, or press ⌘N to pick from the apps that you have built for the Simulator in Xcode. **Run With…** asks for the device, the iOS version, the data to start with and more.

The mouse is a finger, and the trackpad scrolls, pinches and rotates. In the app's window, View ▸ Show Inspector has the conditions it runs under, such as text size and location, its [layers](docs/inspect.md), its data and its log.

## Drive an app from the command line

If Showcase is still open from above, quit it with ⌘Q first.

```sh
export PATH="$PWD/build/bin:$PATH"

simrun run --detach --headless --mute build/apps/Showcase.app
simrun eval Showcase 'app.snapshot()'
simrun eval Showcase --snapshot 'await app.getByRole("button", { name: "Keyboard" }).tap()'
simrun quit Showcase
```

The first script prints the screen as text. The second taps a button and prints the next screen. Scripts are JavaScript, find elements through accessibility and wait for them, much like Playwright. The [API](skills/simrun/reference/api.md) has the rest.

- `simrun build` and `simrun reload` [build an app and load edited Swift code](skills/simrun/reference/build.md) into it while it runs.
- `simrun capture` [takes pictures](skills/simrun/reference/look.md) of many screens, devices and settings at once and compares them with an earlier run.
- `simrun test` [runs XCTest, Swift Testing and UI tests](skills/simrun/reference/test.md).
- `-p <name>` gives a run data of its own, so several copies of an app can run side by side.

`simrun help` lists all commands, `simrun help <command>` their options.

## Install

```sh
tools/publish
```

This makes a release build from a clean checkout, puts it into `~/.local/share/simrun` and links `~/.local/bin/simrun`, which has to be on your `PATH`. It also links the [skill](skills/simrun/SKILL.md) that teaches Claude Code, Codex and Gemini to use SimRun, if you have them. The build in `build/` is another app, SimRun Dev, with settings and data of its own.

## What doesn't work

- Builds from the App Store, because they are encrypted. Development and ad hoc builds for a device do run.
- Apps without scenes (`UIScene` or a SwiftUI `App`), if they are linked with the SDK of iOS 27 or later.
- App extensions other than widgets.
- Drag and drop between two apps, or between an app and the Mac.

The [reference](docs/reference.md#known-gaps) lists the smaller gaps.

## More

- [Architecture](docs/architecture.md): how SimRun works and where to find what in the source.
- [Reference](docs/reference.md): exit statuses, JSON, environment variables.
- [Checks](docs/checks.md): how to test a change.

[MIT License](LICENSE)
