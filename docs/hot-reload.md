# Hot reload

`skyroom reload` puts changed Swift code into a running app, for iOS or macOS, which keeps its process, its navigation and its state. It needs only
the products of the last Debug build. How to use it is in the skill's [build.md](../skills/skyroom/reference/build.md).

## What can change

| Change | Result |
|---|---|
| the code of functions, methods, accessors and closures, also of Swift subclasses of UIKit and AppKit classes and `@Observable` models | reloaded |
| new functions, methods, types and files | reloaded. A new method of a class that isn't final is `final` until the relaunch |
| a `body` whose value has another type | needs `run --reload` |
| another stored property in a view, view modifier or style | needs `run --reload`, that view's own `@State` starts over |
| the initial value of a global or static variable | the variable starts from the new value |
| another stored property elsewhere, an enum case, a superclass, a removed requirement or overridable method, the body type of an `App`, `Scene` or `ToolbarContent` | a build and a relaunch |

- Views in a changed structure that got another identity start with new `@State`. A `NavigationLink(destination:)` whose view got
  other stored properties pops back.
- Calls that are on the stack or suspended finish in the old version. So do closures the app stored before, if the function that
  makes them now has other closures.

## Which files, which commands

- The app lists the object files its images were linked from (`OSO` symbols). A Debug build loads packages' frameworks from
  `PackageFrameworks` beside the app, not from the copies inside it. Of a macOS app a copy runs, so `SKYROOM_APP` names the one that
  was built.
- Xcode's build description (`XCBuildData/*.xcbuilddata/task-store.msgpack`) has the `swiftc` command of each module. Only the
  changed files are primary files in it.
- With `COMPILATION_CACHE_ENABLE_CACHING` debug info can call folders `/^src`. `compilation-prefix-map.json` says what they are.
  The cache's explicit modules aren't used.
- An object file newer than the app is loaded as it is, if its source wasn't edited since the oldest known `skyroom build` of the app
  began. Otherwise the compiler may have read it before the edit, as it writes the object file seconds later, and the source is compiled
  again, once in each run of the app. The dates of files don't tell which build made an object, so none is trusted more than that.
  When `xcodebuild` itself began to build, nobody knows.
- A reloaded module's interface goes to a temporary directory. The build's products are never written.

## Linking in the process

`dlopen` can't do it: a dylib can't see private symbols, and brings a second copy of each type and static. `src/reload/`
links the object file itself:

- **`link.m`** places the sections within 2 GB of the app. Whatever has an identity (type metadata, statics, classes, descriptors)
  is bound to the app's. Caches that depend on code (`MD`, `MK`, `ML`, `WL`) are not: an old witness table in one made an app
  crash.
- **`compat.m`** compares types and signatures and refuses before anything is touched.
- **`patch.m`** writes a jump at the start of each old function. The page is copied, changed and mapped over the original with
  `vm_remap`, which SIP allows in the process itself. A function of one or two instructions gets a short jump to a long one, in the
  empty end of the image's code or in free memory near it, of which a macOS app may have none.
- **`redraw.m`** invalidates every AttributeGraph (`AG::Graph::value_mark_all`) and lays out the app's own views. UIKit's are left
  alone: told to lay out, the iPhone Duo's vertical bar grows over the screen. Tables and collections whose data source class
  changed are reloaded. `uikit.m` and `appkit.m` know the views.
- A function is left alone when old callers couldn't deal with the new one, such as one whose `some View` has another type.

Views with an `injected` method get it called, and `INJECTION_BUNDLE_NOTIFICATION` is posted, as InjectionIII does.

## `run --reload`

SwiftUI fixes the type of a body when it first shows the view. With `--reload`, `erase.m` changes the conformances of the app's
own views, modifiers and styles at launch, so that their body is an `AnyView`. For changed stored properties `renew.m` makes the
view a new type, and the files that use it follow. This takes 80 to 490 ms of the launch, and `AnyView` hides the structure, so
don't measure drawing with it.

Nearly all of a reload is the compiler: 0.4 s in an app of 6 files, 1.4 s in one of 1,400, on an M1 MacBook Air.
`tests/reload/test.py` is the check.

## Not supported

- Optimized builds and app extensions are untested.
- Objective-C, C and resources. Macros and build phases that generate sources run only in a build.
- A file with thread-local variables.
- An app that its sandbox keeps from the object files: an iOS app with `--sandbox`, a macOS app built in a folder that is closed to it
  ([macos.md](macos.md#what-is-not-isolated)). `skyroom reload` says so.
- After a build with `xcodebuild` or Xcode, changes in other files than Swift aren't seen.
