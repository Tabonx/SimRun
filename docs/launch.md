# Launching apps

Where the time between `simrun run` and an app's content goes, and what SimRun does about it.
The large app that was measured is the same SwiftUI app throughout.

## Where the time went

Half of a large app's launch was dyld looking for libraries that were already loaded. The Simulator's dyld (dyld_sim)
has no prebuilt loaders. For each dependency of each image it goes through the loaded images and asks each whether it
has that path. An image from the runtime's shared cache has another path than its install name, so
`JustInTimeLoader::matchesPath` parses its Mach-O header each time, for about 400 ns. The large app loads 1004 images, which
takes 1.2 s of CPU time before `main`. It takes as long in the Simulator.

## Templates

For each app that has run, SimRun keeps a process of it that stopped right after dyld had loaded it: a template
(`src/sim/shims/template/`, `src/host/simrund/session/template.m`). A launch is a fork of it.

- `template.dylib` is the first inserted library, so its constructor runs before any code of the app or of a framework.
  There it is still the only thread, and it waits for launches (`include/template_proto.h`).
- A fork gets its own arguments, environment, working directory, stdio, session port and launchd namespace. dyld's port
  variables still have the template's values, so they are set again.
- The first launch of an app makes its template and is forked from it as well.
- The template is the app's parent. It reports the exit status to SimRun.
- `ps` shows a template as `simrun: ready to launch <App>`, and an app with its real arguments, cut to the length the
  template's had.

`SIMRUN_TEMPLATES=0` in `simrun`'s environment launches without one.

### When a template is used

An app must never start as an older build. SimRun keeps the device, inode, size, mtime and ctime of every file the
template was loaded from outside the shared cache, and of the folders they are in. It compares them before each launch.
A file that changed while the template was loading makes it unusable too.

For an inserted library that dyld didn't load from its path it keeps what is at that path, if only that there is nothing.
Xcode inserts libraries that are only in the runtime, or in a disk image that is no longer mounted, and those don't
change. A library that was missing is noticed when it comes back. One that is weakly linked, or inserted by an `@rpath`,
isn't, unless one of the files or folders above changed with it. Signing the app again does that.

What dyld, libobjc and libSystem read before the template stops can't be changed in a fork. So a template is only for
the same executable, the same number of arguments and the same values of those variables (`ReadBeforeFork`). Another
launch gets another template.

After a build with `simrun build` SimRun makes the templates of the apps in its products folder anew, while nobody waits for
them. The first launch of a large app then takes 0.3 s instead of 1.1 s.

If a template can't be made or doesn't answer, the app is spawned as before.

### How many are kept

The four used last, each for an hour after the app's last launch, also when a build has made it anew since. One takes
5–7 MB, the server and its daemons 80 MB. None is kept when macOS reports critical memory pressure or SimRun quits. A
template whose apps still run stays until they have quit.

### What runs beside an app

SpringBoard and its daemons ([springboard.md](springboard.md)) have templates too, eight at most, 4–14 MB each, kept as
long. The app asks SimRun for a fork (`SR_MSG_HELPER`, `SRSpawnHelper`) and spawns the process itself if there is none. A
confined app ([isolation.md](isolation.md)) always does, because a fork of a template would be outside its sandbox.

From an app's request for a permission to the alert, with a load average of 10–20 on an M5 Pro:

| | Until the alert | CPU time |
|---|---|---|
| Spawned one after the other | 11.5 s | 10.3 s |
| Spawned at once | 7.0–8.7 s | 10.8 s |
| Forked | 4.9–5.2 s | 4.5 s |

## The shared cache

A runtime since iOS 27 has a shared cache of its libraries. For older ones CoreSimulator builds one per build of macOS,
in `/Library/Developer/CoreSimulator/Caches/dyld`, and SimRun uses that (`SharedCacheDirectory`, `device/environment.m`).
Without one, each process loads its libraries from their files: on iOS 26.5 Hello then takes 0.71 s of CPU time instead
of 0.23 s, and so does every daemon. After an update of macOS that lasts until CoreSimulator has built the cache again.

## dyld's search

So SimRun replaces `matchesPath` in a template's dyld_sim before that runs (`SpeedUpPathSearch`, `template/dyld.c`). The
template loads faster, and its forks inherit the change for what they load later: accessibility, the keyboard, soft-linked
frameworks. For images of the shared cache it compares the path the loader has. All others go to the original.

macOS gives SimRun no task port of an app, but a process may ask its parent to debug it. `simbox` does so and becomes the
app. SimRun stops it once where the Mac's dyld has mapped dyld_sim, changes that and lets go (`template/loading.c`). A
simbox that takes longer than 5 s is ended, and the program started without it. If the Mac's dyld isn't as expected, the
template replaces the function itself after loading.

| Template | CPU time before | After |
|---|---|---|
| SystemTest | 1.41 s | 0.14 s |
| SUI | 0.18 s | 0.04 s |

The page is only replaced if the instructions there are the expected ones. With another dyld_sim nothing is changed, and
the app loads as slowly as before. This works with SIP on, because Simulator apps have no hardened runtime.

| The large app or SUI, main thread | Before | After |
|---|---|---|
| UIKit's accessibility bundle (466 images), on a script's first look | 1.0–1.4 s | 0.14 s |
| First focus of a text field | 0.29 s | 0.11 s |

## Swift conformances

Two thirds of the CPU time of the large app's launch was the Swift runtime looking up protocol conformances. For a type it has not
seen yet it asks dyld, which has a table for the shared cache and, on a device and the Mac, one for the app's libraries.
In a Simulator process neither helps, in Simulator.app as here:

- dyld_sim has no table of the app's libraries (`_dyld_has_preoptimized_swift_protocol_conformances` is always false).
- The Mac's libsystem_kernel, libsystem_platform and libsystem_pthread take the place of the cached ones, so
  `dyld_shared_cache_some_image_overridden` is true. The runtime then goes through the conformances of every cached
  library as well, for each question. SwiftUI and AttributeGraph ask tens of thousands in a launch.

`app/swift/conformances.m` answers both. It interposes the functions dyld has for this, with an index of the app's
conformances, and says that the cache is overridden only if a library with conformances overrides a cached one. A library
is left to the runtime's search if it has a conformance that another one has too, unless the compiler made both for a type
imported from C.

With `SWIFT_DEBUG_VALIDATE_SHARED_CACHE_PROTOCOL_CONFORMANCES=1` in the app's environment the runtime compares each answer
with its own search and aborts at a difference. The `conformances` check does that, and the large app's launch passes it.
`CONFORMANCES_DISABLE=1` turns the index off. The runtime asks for an index only if its libraries come from a shared cache.

| A detail screen of the large app, until it is idle | Before | After |
|---|---|---|
| CPU of the app | 4.9 s | 1.9 s |
| Instructions | 20.1 billion | 8.0 billion |

## Log messages

With every `os_log` message, libtrace looks up diagnosticd, which streams messages to Console. SimRun has none, and libtrace
doesn't remember the answer. Each message was a round trip to simns. `app/system/oslog.m` gives the answer in the app, which
saves 230 ms of the large app's launch and 110 ms of simns's. The `oslog` check counts the messages.

## Muting

CoreAudio mutes a process by a property, and setting it loads CoreAudio and connects to coreaudiod. A muted app that plays
nothing needs neither. So `app/audio/mute.m` sets the property when CoreAudio connects by itself, which saves 100–160 ms of
the large app's launch. The `mute` check covers an app that is silent and one that plays.

## What macOS does with an app

Asking IconServices for an app's icon registers the app with macOS, and `siriactionsd` and Spotlight then index it. So
SimRun asks only when it draws the icon (`SRAppInfo`), which a headless launch never does.

## Priority

A process without a role runs its main thread at priority 31. Apps in the Simulator have 47. On a busy Mac SimRun's apps
waited behind everything else: with a load average of 40–147 the large app had its content after 9.1 s, in the Simulator after
2.9 s. Now apps and their web views' processes are spawned as apps with the role `UI_NON_FOCAL` (`include/approle.h`), which is priority 46.

The kernel refuses to give the main thread of a fork a QoS class. So the fork sets the thread's precedence instead,
and restores the class that libpthread remembers, which libdispatch passes on.

## Numbers

Medians of 7 launches in ms since the command, the three run alternately, on an Apple M5 Pro with a load average of
5–10. "Content" is when the windows first had 90 % of the layers they settle on.

| | SimRun | `SIMRUN_TEMPLATES=0` | Simulator |
|---|---|---|---|
| Large app: `UIApplicationMain` | 92 | 1288 | 1394 |
| Large app: first layers | 322 | 1454 | 1531 |
| Large app: content | 1377 | 2505 | 2432 |
| SUI: `UIApplicationMain` | 55 | 228 | 323 |
| SUI: content | 219 | 383 | 495 |

What is left of the large app's launch is SwiftUI and its own code. The first launch after a build still makes a template,
unless `simrun build` has.

## The very first launch

What a launch costs depends on what is there already. The large app on an idle M1 MacBook Air, iOS 27.3, medians of 3, from the
command to the first frame:

| New | Before | Now |
|---|---|---|
| nothing: the server runs and has a template | 0.4 s | 0.4 s |
| the app's build | 2.3 s | 2.3 s |
| SimRun, or its server isn't running | 2.0 s | 2.0 s |
| the data directory | 7.4 s | 2.2 s |
| everything, also the runtime | 7.9 s | 4.1 s |

- Starting the server takes 0.4 s and making the template 1.1 s. A template dies with its server.
- Five seconds were `simshell`, which asks the runtime's SpringBoard for the device's metrics
  ([fidelity.md](fidelity.md#the-devices-metrics)). dyld searched for SpringBoard's libraries nearly all of that time, so
  it now replaces `matchesPath` as templates do, before it loads SpringBoard.
- Its answers were in each data directory. Now the Mac has them once, so publishing SimRun or a fresh data directory
  doesn't ask again.

## Memory

`tests/launch/cost.py --apps 8 --idle 20` on a server just started, with a detail screen of the large
app. An app's memory is its own and what it adds to SimRun's processes:

| | Before | After |
|---|---|---|
| each further app | 243 MB | 135 MB |
| SimRun, with 8 apps | 1058 MB | 432 MB |

SimRun accounts for the app's surfaces and GPU memory. An app whose screen is still gives all but one of the surfaces back
([render.md](render.md#memory-of-a-still-screen)).

Of the 135 MB the app has 84 and SimRun 51. In the Simulator the same screen takes 50 MB in the app, 15 MB more in backboardd,
which holds its images, and 13 MB more in SimMetalHost. The rest is what each app has to itself here and the Simulator has
once: a render server with its Metal queue and caches, the surface on screen, the status bar and the script engine.

48 idle copies of the large app ran beside a Simulator on a MacBook Air with 16 GB, and nothing was swapped. macOS
compressed what they didn't touch and dropped files it had cached. The 48th launch took 1.2 s and a screenshot 0.4 s, as with 10 of them. So
SimRun neither queues launches nor quits idle apps. What a slow Mac runs out of first is CPU time: eight launched at once
take 2.5 s each, sixteen 5 s.

## What didn't work

| Attempt | Result |
|---|---|
| Clearing the bit in dyld's loaders that makes `matchesPath` parse the header | no gain: images that aren't loaded yet are compared with all others |
| A changed copy of dyld_sim, for a template that is made faster | the kernel refuses one that Apple didn't sign |
| `pthread_set_qos_class_self_np` and `THREAD_QOS_POLICY` in a fork | the kernel refuses both for the main thread |
| Clearing the same bit for `dladdr` | 41 to 36 ms for 1018 images: the time goes to reading their headers from memory |
| Warming the pages a fork will touch | nothing to gain: a launch copies 850 pages, and has 43,700 faults with a template, 48,600 without |
| Forking after more of UIKit's setup | all `dispatch_once` blocks together take 126 of the large app's 1651 ms, and most need the app or its connections |
| `CARenderServerPurgeServer` for a still app | 24 MB less in SimRun, but 300 ms of CPU to make the shaders again, and the status bar's clock wakes each app every minute |
| `malloc_zone_pressure_relief` in the app and SimRun, `shrinkFootprintWhenIdle` for the script engine | 0 and 1 MB |

## Measuring and testing

```sh
make -j4 core test-apps build/tests/probe.dylib
tests/launch/bench.py --spawned --simulator <udid> --runs 7 build/apps/SUI.app
tests/launch/bench.py --load 30 build/apps/SUI.app        # beside 30 busy processes
tests/launch/cost.py --apps 8 --idle 10 build/apps/SUI.app   # CPU and memory, of the app and of each process of SimRun
python3 -m unittest discover -s tests/launch
```

If an app suddenly takes much longer between `UIApplicationMain` and `didFinishLaunching`, look whether it loads
accessibility at launch. The setting for that is shared by all apps of a data directory
([scripting.md](scripting.md)).
