# Builds without xcodebuild

`simrun build` makes what `xcodebuild` makes, in the same build folder, without starting `xcodebuild` each time.

```bash
simrun build build-for-testing -project App.xcodeproj -scheme App -derivedDataPath build/dd \
  -destination 'generic/platform=iOS Simulator'      # once, with xcodebuild's arguments
simrun build                                         # from then on, anywhere in the project's folder
```

It prints errors and warnings only, and exits with 1 when the build fails. `simrun reload` uses it for a change that needs
a build ([hot-reload.md](hot-reload.md#when-a-change-needs-a-build)).

## How it works

A build with nothing to do costs `xcodebuild` seconds: it starts, resolves the package graph and describes the project
to `SWBBuildService`, the process that builds. The service itself needs a few tenths of a second.

- The first build is `xcodebuild`'s own, with `SWBBUILDSERVICE_PATH` set to a link to `simrun`. That one starts the real
  service and passes everything on. It keeps what `xcodebuild` said: the session, the project's signature, the build
  request and the answers about signing.
- After that a process of `simrun` keeps a service running and sends it the recorded request again. The service finds
  the changed files, runs the tools and writes to its own database, as it does for Xcode.
- The protocol is in the source of [swift-build](https://github.com/swiftlang/swift-build). A frame is a channel, a
  length and msgpack. The service refuses a length that isn't in its shortest form.
- The process ends after 10 idle minutes, or when the Mac runs out of memory. The service takes 0.4 to 1.4 GB.

`src/host/simrun/build/` has `recording.m` (what is kept, and when it is out of date), `service.m` (the protocol, the
recorder and the process that keeps the service) and `command.m`.

## When xcodebuild is used again

The command says so, with the reason, and records again:

- A file or folder in the project's folders is new or gone, or `Package.swift`, `Package.resolved`, a scheme, a test plan,
  the project or the file given with `-xcconfig` changed.
- A target is signed in another way, for example with other entitlements.
- Another Xcode is selected, or the build folder was removed.

It is used for every build when a package has a build tool plugin, which `xcodebuild` itself runs, or when the
scheme runs scripts before or after a build.

## What differs from xcodebuild

- There is no log in Xcode's format in `Logs/Build`, and no result bundle.
- Scripts in build phases see the environment of the recorded build.
- `test`, `archive`, `clean` and other actions are refused.

Both can take turns in one build folder. After `simrun build`, `xcodebuild` compiles nothing and changes no product, and
the other way round. Only after a cancelled build it compiles a few files once more, as after one of its own.

The service remembers what it built. After a build that was cancelled that is wrong: it left out files that depend on a
changed interface. So it is started anew then, and when `xcodebuild` has built since.

`xcodebuild` orders the files of packages by a random hash, so it plans anew each time. `SWIFT_DETERMINISTIC_HASHING=1`
stops that. It takes 2.5 s of CPU time off a build of the app below, also without `simrun`.

## Time

Medians of 5 rounds on an M5 Pro, load average 7 to 30, `build-for-testing` of an app with 96 targets and 1,000 Swift files.
The two took turns, each with an edit of its own:

| Edited | `simrun build` | `xcodebuild` |
|---|---|---|
| nothing | 0.3 s | 10.8 s |
| a view in the app target | 5.5 s | 15.5 s |
| a function in the package next to the app | 3.1 s | 14.7 s |
| a function in the package's lowest module | 3.6 s | 14.0 s |
| a new public method in the lowest module | 13.2 s | 21.4 s |

What is left is the compiler, the linker and code signing. The last row is seven modules one after another, each planned,
compiled and linked by Xcode's own tools. The build after `xcodebuild`'s takes 2 s more, for the service starts.

## Checking it

`make check CHECK=build` builds a small app with a package both ways, compares the products, cancels builds and lets
`reload` fall back.
