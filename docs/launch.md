# Launching apps

Half of a large app's launch was dyld looking for libraries that were already loaded, and most of the rest the Swift runtime
looking up conformances. This is what SkyRoom does about both. "The large app" is the same SwiftUI app throughout.

## Templates

For each app that has run, SkyRoom keeps a process that stopped right after dyld had loaded it (`shims/template/`,
`session/template.m`). A launch is a fork of it.

- `template.dylib` is the first inserted library, so its constructor runs while there is only one thread, before any code of the
  app.
- A fork gets its own arguments, environment, stdio, session port and namespace. dyld's port variables still have the template's
  values and are set again.
- The template is the app's parent and reports the exit status. `ps` shows it as `skyroom: ready to launch <App>`.
- What dyld, libobjc and libSystem read before the template stops can't be changed in a fork. So a template serves only the same
  executable, number of arguments and values of those variables (`ReadBeforeFork`).
- **An app must never start as an older build.** SkyRoom compares device, inode, size, mtime and ctime of every file loaded from
  outside the shared cache, and of their folders. For an inserted library that dyld didn't load from its path it keeps what is at
  that path, even if that is nothing. A missing library that is weakly linked, or inserted by an `@rpath`, isn't noticed when it
  comes back, unless another of the files changed.
- The four used last are kept, for an hour after the app's last launch, 5 to 7 MB each. `skyroom build` makes them anew. None is
  kept under critical memory pressure.
- SpringBoard, its daemons and the processes of web views have templates too, 14 at most (`SR_MSG_HELPER`). Apps share them. A
  confined app spawns them itself, as a fork would be outside its sandbox.
- If there is no template, the app is spawned.

## The shared cache

A runtime since iOS 27 has a shared cache. For older ones CoreSimulator builds one per build of macOS, in
`/Library/Developer/CoreSimulator/Caches/dyld`, and SkyRoom points `DYLD_SHARED_CACHE_DIR` there. After an update of macOS there is
none until CoreSimulator has built it again. Then every process loads its libraries from files, and Hello takes 0.71 s of CPU time
instead of 0.23 s.

## dyld's search

dyld_sim has no prebuilt loaders. For each dependency of each image it asks each loaded image whether it has that path. An image
from the shared cache has another path than its install name, so `JustInTimeLoader::matchesPath` parses its header each time, for
400 ns. With 1,004 images that is 1.2 s of CPU time before `main`.

- SkyRoom replaces `matchesPath` in a template's dyld_sim (`SpeedUpPathSearch`, `template/dyld.c`), and forks inherit it for what
  they load later.
- macOS gives SkyRoom no task port of an app, but a process may ask its parent to debug it. `simbox` does so and becomes the app.
  SkyRoom stops it once dyld has mapped dyld_sim, changes that and lets go (`template/loading.c`). It works with SIP on, because
  Simulator apps have no hardened runtime.
- The page is replaced only if its instructions are the expected ones. Otherwise the app loads as slowly as before.

SystemTest's template takes 0.14 s of CPU time instead of 1.41 s, and UIKit's accessibility bundle (466 images) 0.14 s instead of
over 1 s.

## Swift conformances

For a type it hasn't seen, the Swift runtime asks dyld, which has a table for the shared cache and, on a device, one for the app's
libraries. In a Simulator process neither helps, in Simulator.app too:

- `_dyld_has_preoptimized_swift_protocol_conformances` is always false for the app's libraries.
- The Mac's libsystem_kernel, libsystem_platform and libsystem_pthread take the place of the cached ones, so
  `dyld_shared_cache_some_image_overridden` is true. The runtime then goes through the conformances of every cached library, for
  each of tens of thousands of questions.

`app/swift/conformances.m` interposes these functions with an index of the app's conformances, and says that the cache is
overridden only if a library with conformances overrides a cached one. A library is left to the runtime if it has a conformance
that another one has too, unless the compiler made both for a type imported from C. The runtime asks for an index only if its
libraries come from a shared cache.

With `SWIFT_DEBUG_VALIDATE_SHARED_CACHE_PROTOCOL_CONFORMANCES=1` the runtime compares each answer with its own search and aborts
at a difference. The `conformances` check does that. A detail screen of the large app takes 1.9 s of CPU time instead of 4.9 s.

## Smaller costs

- **Log messages.** libtrace looks up diagnosticd with every `os_log` message and doesn't remember that there is none.
  `app/system/oslog.m` answers in the app.
- **Muting.** Setting CoreAudio's mute property loads CoreAudio and connects to coreaudiod, 100 to 160 ms. `app/audio/mute.m` sets
  it when CoreAudio connects by itself.
- **Icons.** Asking IconServices for an app's icon registers the app with macOS, and `siriactionsd` and Spotlight index it. SkyRoom
  asks only when it draws one.
- **Priority.** A process without a role runs its main thread at priority 31, the Simulator's apps at 47. SkyRoom's are spawned as
  apps with the role `UI_NON_FOCAL`, 46. The kernel refuses to give a fork's main thread a QoS class. So the fork sets the
  thread's precedence, and restores the class that libpthread remembers.

## Numbers

Medians of 7 launches in ms on an M5 Pro, load average 5 to 10. "Content" is when the windows first had 90 % of their layers.

| | SkyRoom | `SKYROOM_TEMPLATES=0` | Simulator |
|---|---|---|---|
| Large app: `UIApplicationMain` | 92 | 1288 | 1394 |
| Large app: content | 1377 | 2505 | 2432 |
| SUI: content | 219 | 383 | 495 |

- On an idle M1 MacBook Air the large app's first frame takes 0.4 s with a template, 2.3 s after a new build, 2.0 s without a
  server, 4.1 s on a new runtime.
- The 4.1 s are mostly the device's metrics, which `simshell` asks SpringBoard for once per Mac
  ([fidelity.md](fidelity.md#the-devices-metrics)).
- Each further large app takes 135 MB: 84 in the app and 51 in SkyRoom, which accounts for surfaces and GPU memory. 48 idle copies
  ran on 16 GB without swapping. CPU time runs out first, so SkyRoom neither queues launches nor quits idle apps for memory.

## What didn't work

| Attempt | Result |
|---|---|
| Clearing the bit in dyld's loaders that makes `matchesPath` parse the header | no gain: images that aren't loaded yet are compared with all others |
| A changed copy of dyld_sim | the kernel refuses one that Apple didn't sign |
| `pthread_set_qos_class_self_np` and `THREAD_QOS_POLICY` in a fork | refused for the main thread |
| Warming the pages a fork will touch | nothing to gain |
| Forking after more of UIKit's setup | most of it needs the app or its connections |
| `CARenderServerPurgeServer` for a still app | 24 MB less, but 300 ms of CPU to make the shaders again, once a minute for the clock |
| `malloc_zone_pressure_relief`, `shrinkFootprintWhenIdle` | 0 and 1 MB |

## Measuring

```sh
make -j4 core test-apps build/tests/probe.dylib
tests/launch/bench.py --spawned --simulator <udid> --runs 7 build/apps/SUI.app
tests/launch/cost.py --apps 8 --idle 10 build/apps/SUI.app   # CPU and memory, of the app and of each process of SkyRoom
```

If an app suddenly takes much longer between `UIApplicationMain` and `didFinishLaunching`, look whether it loads accessibility at
launch. That setting is shared by all apps of a data directory ([scripting.md](scripting.md#the-accessibility-tree)).
