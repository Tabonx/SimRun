# Launching apps

Where the time between `simrun run` and an app's content goes, and what SimRun does about it.

## Where the time went

Half of a large app's launch was dyld looking for libraries that were already loaded. The Simulator's dyld (dyld_sim)
has no prebuilt loaders. For each dependency of each image it goes through the loaded images and asks each whether it
has that path. An image from the runtime's shared cache has another path than its install name, so
`JustInTimeLoader::matchesPath` parses its Mach-O header each time, for about 400 ns. Epoch loads 1004 images, which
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

`SIMRUN_TEMPLATES=0` in `simrun`'s environment launches without one.

### When a template is used

An app must never start as an older build. SimRun keeps the device, inode, size, mtime and ctime of every file the
template was loaded from outside the shared cache, and of the folders they are in. It compares them before each launch.
A file that changed while the template was loading makes it unusable too.

What dyld, libobjc and libSystem read before the template stops can't be changed in a fork. So a template is only for
the same executable, the same number of arguments and the same values of those variables (`ReadBeforeFork`). Another
launch gets another template.

If a template can't be made or doesn't answer, the app is spawned as before.

### How many are kept

The four used last, each for 10 minutes after its last launch. None is kept when macOS reports critical memory pressure
or SimRun quits. A template whose apps still run stays until they have quit.

## dyld's search

Templates don't help with what an app loads later: accessibility, the keyboard, soft-linked frameworks. So a template
also replaces `matchesPath` in its copy of dyld_sim (`SpeedUpPathSearch`, `template/dyld.c`), and its forks inherit that.
For images of the shared cache it compares the path the loader has. All others go to the original.

The page is only replaced if the instructions there are the expected ones. With another dyld_sim nothing is changed, and
the app loads as slowly as before. This works with SIP on, because Simulator apps have no hardened runtime.

| Epoch or SUI, main thread | Before | After |
|---|---|---|
| UIKit's accessibility bundle (466 images), on a script's first look | 1.0–1.4 s | 0.14 s |
| First focus of a text field | 0.29 s | 0.11 s |

## Priority

A process without a role runs its main thread at priority 31. Apps in the Simulator have 47. On a busy Mac SimRun's apps
waited behind everything else: with a load average of 40–147 Epoch had its content after 9.1 s, in the Simulator after
2.9 s. Now apps and their web views' processes are spawned as apps with the role `UI_NON_FOCAL` (`include/approle.h`), which is priority 46.

The kernel refuses to give the main thread of a fork a QoS class. So the fork sets the thread's precedence instead,
and restores the class that libpthread remembers, which libdispatch passes on.

## Numbers

Medians of 7 launches in ms since the command, the three run alternately, on an Apple M5 Pro with a load average of
5–10. "Content" is when the windows first had 90 % of the layers they settle on.

| | SimRun | `SIMRUN_TEMPLATES=0` | Simulator |
|---|---|---|---|
| Epoch: `UIApplicationMain` | 92 | 1288 | 1394 |
| Epoch: first layers | 322 | 1454 | 1531 |
| Epoch: content | 1377 | 2505 | 2432 |
| SUI: `UIApplicationMain` | 55 | 228 | 323 |
| SUI: content | 219 | 383 | 495 |

What is left of Epoch's launch is SwiftUI and its own code. The first launch after each build still makes a template and
takes as long as one without.

## The very first launch

What a launch costs depends on what is there already. Epoch on an idle M1 MacBook Air, iOS 27.3, medians of 3, from the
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

An idle Epoch without a window takes about 170 MB: 80 MB itself, 61 MB for five pictures of its screen (CoreAnimation
draws into three, SimRun keeps [two](render.md#frame-ownership-tearingflicker-fix)), and what the GPU driver keeps. It takes
no CPU time.

48 of them ran beside a Simulator on a MacBook Air with 16 GB before it swapped anything. macOS compressed what they
didn't touch and dropped files it had cached. The 48th launch took 1.2 s and a screenshot 0.4 s, as with 10 of them. So
SimRun neither queues launches nor quits idle apps. What a slow Mac runs out of first is CPU time: eight launched at once
take 2.5 s each, sixteen 5 s.

## What didn't work

| Attempt | Result |
|---|---|
| Clearing the bit in dyld's loaders that makes `matchesPath` parse the header | no gain: images that aren't loaded yet are compared with all others |
| A changed copy of dyld_sim, for a template that is made faster | the kernel refuses one that Apple didn't sign |
| Replacing `matchesPath` in a new template from SimRun | macOS gives SimRun no task port of the app |
| `pthread_set_qos_class_self_np` and `THREAD_QOS_POLICY` in a fork | the kernel refuses both for the main thread |

## Measuring and testing

```sh
make -j4 core test-apps build/tests/probe.dylib
tests/launch/bench.py --spawned --simulator <udid> --runs 7 build/apps/SUI.app
tests/launch/bench.py --load 30 build/apps/SUI.app        # beside 30 busy processes
python3 -m unittest discover -s tests/launch
```

If an app suddenly takes much longer between `UIApplicationMain` and `didFinishLaunching`, look whether it loads
accessibility at launch. The setting for that is shared by all apps of a data directory
([scripting.md](scripting.md)).
