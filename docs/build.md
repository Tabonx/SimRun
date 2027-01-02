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
- After a cancelled build the service remembers wrongly what it built and leaves out files that depend on a changed interface. After
  one that another build kept from its database it builds nothing any more. So it is started anew then, and when `xcodebuild` has built since.
- The scripts that the scheme runs before and after a build are `xcodebuild`'s own work. It prints each with its environment, so
  after the first build `skyroom` runs them itself (`scripts.m`): in the same order, with the variables of the command that builds now and
  those that `xcodebuild` added, and with the same effect of a failure. If it shows only after those before the build that `xcodebuild` has
  to build, they run a second time, in `xcodebuild`.
- `xcodebuild` orders the files of packages by a random hash, so it plans anew each time. `SWIFT_DETERMINISTIC_HASHING=1` stops
  that and saves 2.5 s of CPU time.

## When xcodebuild is used again

The command says why, and records again:

- A file or folder of the project is new or gone, or `Package.swift`, `Package.resolved`, a scheme, a test plan, the project or
  the `-xcconfig` file changed.
- A target is signed in another way, another Xcode is selected, or the build folder was removed.
- The scheme runs scripts, and an `.xcconfig` file or a variable of the command changed: what the scripts get can depend on it. Only
  variables that tell one terminal, login or agent from another don't count, such as `TERM_SESSION_ID` (`Variables` in `recording.m`).
- A script that the scheme runs before a build changed the project.
- The last build failed before the service was asked, or, with `build-for-testing`, at all: `xcodebuild` writes the `.xctestrun` at the end.
- The project changed during the last build with `xcodebuild`, by the build or an edit. `skyroom reload` builds again for it too, unless the
  same file changed during the build before as well. A file that the build wrote as it was doesn't count, from the second build on, and
  from the first if a build phase names it among its outputs and writes it in place, not as a new file.
- Always, if a package has a build tool plugin. `xcodebuild` itself runs plugins and their `.prebuildCommand`s, whose environment its log
  doesn't show. A plugin that makes only `.buildCommand`s can read files outside of the target's folders, and nothing tells which.
- Always, if the scheme does more than run scripts, such as sending an email.

## What differs

- There is no log in Xcode's format in `Logs/Build`, and no result bundle.
- Scripts in build phases see the environment of the recorded build.
- `test`, `archive`, `clean` and other actions are refused.

On an M5 Pro, `build-for-testing` of 96 targets and 1,000 Swift files takes 0.3 s with nothing to do, where `xcodebuild` takes
10.8 s. After an edit in the app target it is 5.5 s and 15.5 s (medians of 5).
