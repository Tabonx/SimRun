# Builds without xcodebuild

`skyroom build` makes what `xcodebuild` makes, in the same build folder. `xcodebuild` spends seconds on starting, resolving the
package graph and describing the project to `SWBBuildService`, the process that builds. The service itself needs a few tenths of a
second.

## How it works

- The first build is `xcodebuild`'s, with `SWBBUILDSERVICE_PATH` set to a link to `skyroom`. That starts the real service, passes
  everything on and keeps what `xcodebuild` said: the session, the project's signature, the build request and the answers about
  signing (`recording.m`).
- After that a process of `skyroom` keeps a service running and sends it the recorded request again (`service.m`). The service
  finds the changed files itself. It plans the next build right away, so it still writes to the build folder when `xcodebuild`
  and the command have ended.
- The protocol is in the source of [swift-build](https://github.com/swiftlang/swift-build). A frame is a channel, a length and
  msgpack. The service refuses a length that isn't in its shortest form.
- The process ends after 10 idle minutes, or when memory runs out. The service takes 0.4 to 1.4 GB.
- After a cancelled build the service remembers wrongly what it built and leaves out files that depend on a changed interface. So
  it is started anew then, and when `xcodebuild` has built since.
- `xcodebuild` orders the files of packages by a random hash, so it plans anew each time. `SWIFT_DETERMINISTIC_HASHING=1` stops
  that and saves 2.5 s of CPU time.

## When xcodebuild is used again

The command says why, and records again:

- A file or folder of the project is new or gone, or `Package.swift`, `Package.resolved`, a scheme, a test plan, the project or
  the `-xcconfig` file changed.
- A target is signed in another way, another Xcode is selected, or the build folder was removed.
- Always, if a package has a build tool plugin, which `xcodebuild` itself runs, or the scheme runs scripts before or after a
  build.

## What differs

- There is no log in Xcode's format in `Logs/Build`, and no result bundle.
- Scripts in build phases see the environment of the recorded build.
- `test`, `archive`, `clean` and other actions are refused.

On an M5 Pro, `build-for-testing` of 96 targets and 1,000 Swift files takes 0.3 s with nothing to do, where `xcodebuild` takes
10.8 s. After an edit in the app target it is 5.5 s and 15.5 s (medians of 5).
