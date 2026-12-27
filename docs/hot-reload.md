# Hot reload

`simrun reload <app>` puts changed Swift code into a running app. The app keeps its process, its navigation and its
state, and draws again. It needs no build settings, no package in the app and no Xcode, only the products of the last
Debug build. SIP can stay on.

```bash
simrun run --reload path/to/MyApp.app      # a plain Debug build
# edit files
simrun reload MyApp                        # or: simrun reload MyApp --watch
```

It prints the functions that changed and exits with 0, or with 1 when the files don't compile (the compiler's messages,
with file and line). The app then goes on as it was.

## When a change needs a build

Build the app with [`simrun build`](build.md) and `reload` does the rest itself. When a change can't be reloaded, or a
resource, an Objective-C file or the project changed, it says so at once, builds, and starts the app again as it was
launched. The app's data stays, its screen and state don't. If the build fails, the app goes on as it was.

After a build with `xcodebuild` or Xcode, `reload` doesn't know how to build. It exits with 8 for a change that needs a
relaunch, and it doesn't see changes in files other than Swift.

## What can change

| Change | Result |
|---|---|
| The code of functions, methods, accessors, closures, async functions; Swift subclasses of UIKit classes; `@Observable` models; private types | reloaded |
| New functions, methods, types and files | reloaded; a new method of a class that isn't final is compiled as `final` until the relaunch |
| A `body` whose value has another type (a view added, a modifier removed) | reloaded, needs `run --reload` |
| Another stored property in a view, view modifier or style | reloaded, needs `run --reload`; that view's own `@State` starts over |
| The initial value of a global or static variable | reloaded, the variable starts from the new value; the others keep theirs |
| Another stored property in any other struct or class, another case in an enum | relaunch |
| Another superclass, protocol requirement or overridable method removed | relaunch |
| The type of an `App`'s, `Scene`'s or `ToolbarContent`'s body | relaunch |

State that is lost although the reload works:

- When a body's structure changes, views inside it that got another identity start with new `@State`. The edited view
  keeps its own.
- When a view that is the destination of a `NavigationLink(destination:)` gets other stored properties, SwiftUI sees
  another link and pops back.

Code that keeps running in its old version:

- Function calls that are on the stack or suspended, until they return.
- Closures the app stored before the reload, when the function that makes them now has other closures or captures.

## Which files, which commands

`info` from the app lists the object files its images were linked from (the `OSO` entries of the symbol tables) and
when the app started. Its images are those in the folder the app is in: a Debug build loads the frameworks of packages
from `PackageFrameworks` next to the app, not from the copies inside it. A source is changed when it is newer than what the app runs
or what the last build compiled. A new file is found when it is in a
folder with other sources of the app, otherwise pass it by name. Xcode's build description
(`Build/Intermediates.noindex/XCBuildData/*.xcbuilddata/task-store.msgpack`) has the `swiftc` command of each module.
`-driver-print-jobs` turns it into a frontend command, and only the changed files are primary files in it. The command
is cached in `$TMPDIR/simrun-reload`, next to what each running app has loaded.

With `COMPILATION_CACHE_ENABLE_CACHING`, debug info can call the folders of a build `/^src` and the like;
`compilation-prefix-map.json` next to a target's object files says what they are. Its explicit modules and its
precompiled bridging header are only in the cache, so a reload does without them: the compiler searches the build's
folders, after the one with the interfaces of reloaded modules, and the dependency file (`.d`) of the build says which
modules a module imports. The first reload takes a few seconds more.

When an object file is newer than the app's start, somebody has built since. It is loaded as it is and nothing is
compiled.

A module compiles against the interfaces of those it imports. For one that was reloaded, the interface is written again to a
temporary directory. The build's own products are never written.

An app that Xcode didn't build needs `--command "swiftc …"`, the command that built it. Without debug info there is no
old object file to compare with, so the names of the changed functions are missing.

## Linking in the process

`dlopen` can't do this job. A dylib can't see the app's private symbols, and it would bring a second copy of each type
and each static. `src/sim/shims/app/reload/` links the object file itself:

- `symbols.m` reads the symbol tables of the app's images, private symbols included.
- `link.m` places the sections in an arena within 2 GB of the app. Whatever has an identity (type metadata, statics,
  Objective-C classes, protocol and type descriptors) is bound to the one the app has. Caches that depend on the code
  are not (`MD`, `MK`, `ML`, `WL`): an old witness table in one of them made an app crash.
- `compat.m` compares types and signatures of the old and the new object first. It refuses before anything is touched.
- `patch.m` writes a jump at the start of each old function. The page is copied, changed and mapped over the original
  with `vm_remap`, which SIP allows in the process itself. A function shorter than the jump gets a branch to one in
  memory of its own near the image.
- `redraw.m` invalidates every AttributeGraph (`AG::Graph::value_mark_all`). It lays out the app's own views again, and
  the views that host SwiftUI, which draw nothing new otherwise. It reloads tables and collections whose data source
  class changed. UIKit's views are left alone: told to lay out, the iPhone Duo's vertical bar grows over the screen.

Views and view controllers with an `injected` method get it called, and `INJECTION_BUNDLE_NOTIFICATION` is
posted, as InjectionIII does.

A function is left alone when old callers couldn't deal with the new one: one whose `some View` result now has another
type. New code calls the new one, and files that use it are compiled again.

## `run --reload`

SwiftUI fixes the type of a view's body when it first shows the view. With `--reload` (`RELOAD=1`), `erase.m` changes
the conformances of the app's own views, modifiers and styles at launch, so that their body is an `AnyView`. A body of
any type then fits.

This costs launch time, 80–210 ms in small apps and 110–490 ms in one of 1,400 files. `AnyView` also hides the structure from
SwiftUI, so don't measure drawing performance with it. Without the flag everything else works, and a changed body type
is refused with a hint.

`renew.m` uses the same mechanism for changed stored properties: the view becomes a new type, and the views that hold
it and the files that use it follow.

## Time

Medians on an M1 MacBook Air, reload and rebuild alternating, for a changed text in a view. A reload is timed from saving
the file until the accessibility tree on the screen has the new text, a rebuild until the new process takes scripts,
without the way back to the screen:

| App | `simrun reload` | incremental `xcodebuild` and relaunch | Load average |
|---|---|---|---|
| Solo, 6 files (7 rounds) | 0.43 s, the compiler 0.31 s | 4.3 s, the build 2.2 s | 4.6 |
| A large app, 271 files in the module and 1,400 in all (5 rounds) | 1.4 s, the compiler 1.0 s | 23 s, the build 19 s | 4.5 |

On an M5 Pro, a third app, of 96 targets and 1,000 files (3 rounds, load average 10, the reloads being the first ones
after a launch and a build):

| Edited | `simrun reload` | `xcodebuild` and `simrun relaunch` |
|---|---|---|
| a text in a view | 1.8 s, the next ones 0.8 s | 18.0 s |
| a stored property in a model, which `reload` builds | 13.5 s | 20.6 s |

Of 80 commits from the large app's history (up to 8 Swift files each), undone and done again in the running app, 70 were reloaded
and 10 refused, and the app never crashed. One took 2.7 s in the median, on a busier Mac: a view with other stored
properties takes the files that use it along.

Nearly all of a reload is the Swift compiler. The app is blocked for the linking and patching only.

`RELOAD_VERBOSE=1` before `simrun run` logs each phase.

## Not supported

- Optimized builds: the compiler inlines and specializes across functions. Untested.
- Objective-C and C sources, and resources (asset catalogs, strings, data models): a change needs a build and a relaunch.
- Macros and build phases that generate sources run only in a build.
- A file with thread-local variables is refused.
- App extensions and watchOS apps are untested.

## Checking it

```bash
tests/reload/test.py            # solo duo cached sui watch build
```

It builds Solo (one module), Duo (an app and a Swift package) and SUI (`swiftc`), runs them in `tools/sandbox`, edits
their copies and checks the screen, the kept state, the refusals and the exit codes.
