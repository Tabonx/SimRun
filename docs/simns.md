# simns, the stand-in for launchd_sim

One `simns --serve` runs per runtime in use. It gives each app a private namespace over a shared global one, and starts the
runtime's daemons on demand. Its control messages are in `include/simns_proto.h`.

## How a Simulator process finds launchd

- Sim libxpc uses the task's bootstrap port. `XPC_SIMULATOR_LAUNCHD_NAME` must be set, its value is unused.
- Without that variable, or with bit 0x2 or 0x80 in `XPC_FLAGS`, libxpc is in null mode and every lookup fails with 0x10000003. A
  Simulator process in null mode gives its children `XPC_FLAGS=0x2`, so the launcher passes `XPC_FLAGS=0x0`.
- Ports from `mach_ports_register` reach a child only by a direct `posix_spawn`. They are lost when a shell in between calls
  `exec`.
- Under lldb the process gets the Mac's bootstrap port, so lookups fail in other ways there.

## Wire protocol

A request has the message ID `0x40000000 | routine` (wants a reply) or `0x10000000 | routine`, and a serialized XPC dictionary as
its body. To decode it with libxpc, reset the ID to the bare type, since `xpc_receive_mach_msg` rejects the routine bits, and keep
the audit trailer.

| Routine | Client API | Request | Reply | Not found |
|---|---|---|---|---|
| 204 | `bootstrap_register2` | name, port (send), flags | error 0 | |
| 206 | `bootstrap_check_in3` | name, flags | port (receive), instance | |
| 207 | `bootstrap_look_up3` | name, targetpid, instance, flags | port (send) | error 1102 |
| 403 | `xpc_event_publisher_activate` | stream | events: [], initial-load-completed: true, error 0 | |
| 406 | the same, arms a poll, one-way | | the reply port has to be held | |
| 712 | a pid's launchd attributes | | 113, no attributes | |
| 804 | `xpc_connection_create_mach_service` | name, type, handle, lookup-handle, flags | port (send), non-launching | error 3 |
| 805 | an XPC listener | name, type 6 | port (receive) | |
| 904 | unknown, an empty dictionary | | ENOTSUP, harmless | |

- Flag 1 of 206 and 207 is a per-process service: the name belongs to the process that checks it in, and `targetpid` names it.
  Accessibility servers are found so (`com.apple.iphone.axserver`). simns keeps it as `name#pid` and looks in every namespace.
- A sim2host service is a normal 804 lookup. The flag only changes how messages are encoded
  ([render.md](render.md#the-host-services)).
- notifyd connects its port only after 403 has answered. If the port of 406 is dropped, notifyd aborts with "Event publisher
  error".

## Daemons

simns reads the runtime's `LaunchDaemons` and `LaunchAgents`. The first lookup of a service of an allowed daemon (`SIMNS_DAEMONS`,
the default is in `daemons.h`) makes its ports, so messages wait there, and starts it.

- **They come back.** simns asks for a port-destroyed notification before it hands over a service port. When the daemon dies, the
  receive right returns with the queued messages, clients' rights stay good, and the next message starts the daemon again. SkyRoom
  restarts cfprefsd so when it resets an app's data.
- An exiting daemon gives its ports back one by one. simns waits for all of them, or the next one would get new ports while
  clients keep the old.
- simns ends its daemons when the server goes away. Those that ignore SIGTERM are killed after 1 s.
- **SpringBoard's own** (`ShellOnly`) are found only by SpringBoard and its helpers. `SIMNS_MSG_DECLARE` has an app own a name
  before the process that will check it in runs ([springboard.md](springboard.md)).
- **A container's own** (`home`): storekitd, calaccessd, remindd, financed and StatusKitAgent keep the data of all apps
  together, but each profile has a container. One runs for the container with a directory in it as its home
  (`Library/SkyRoom/Calendar/<runtime build>`), until its last app ends. storekitd does so only if there is a file `on` in the
  directory. The others are never shared (`ContainerOnly`).

| Daemon | What needs it |
|---|---|
| trustd | every TLS handshake, else -9808 and -1202. Plain sockets and `getaddrinfo` need no daemon |
| notifyd | `notify_*`. On iOS 18 geod too, which force-unwraps its token |
| cfprefsd | preferences that last |
| geod | MapKit's tiles, search and directions, `CLGeocoder` |
| containermanagerd | app groups, 0.4 s on first use |
| nsurlsessiond | background URLSession, else error -1 |
| configd_sim | `nwi_state`, which AssistantServices asks. It asserts without the Mac's configd, which the server passes in |
| systemsoundserver-simd | system sounds and keyboard clicks |
| ids_simd, nanoregistryd | locationd, which hangs without them |
| filecoordinationd | `NSFileCoordinator` |

- **containermanagerd deletes containers it has no metadata for**, when it starts (`_cleanupOrphanedDataForDirectories:…`) and
  when it scans the folder (`_handleUnrecoverableCorruptContainerPath:`). SkyRoom's have none, so every app's data was gone.
  `containermanagerd.dylib` skips both. If a runtime lacks one of these methods it ends the daemon: no app groups rather than no
  data. It also gives each runtime its own database, which the daemon opens for itself alone.
- **App groups of a profile:** the app and cfprefsd turn the group's path into the profile's where they get it from
  `libsystem_containermanager` (`common/groups.c`).
- **nsurlsessiond** takes a client only if it can tell its bundle ID: from iOS 27 by the code signature's identifier, before that
  by the `application-identifier` entitlement, also in `__TEXT,__entitlements`.
- **securityd** gets a database for each runtime build, because an older one marks a newer one's as corrupt.
- **Sound:** sim CoreAudio is a client of the Mac's coreaudiod (`com.apple.audio.audiohald`), which the server looks up and passes
  on, again when it restarts. CoreAudio keeps a process's output running from its first sound, with an assertion against idle
  sleep. So simns stops the sound server with the last app.

## Jobs

The runningboardd beside SpringBoard has launchd run what it manages. simns answers what `_launch_job_routine` asks (routines 711
to 720 and 1000 to 1016). It runs an app of the runtime that SpringBoard launches, and extensions of the app itself. A job's
processes end with the app. Each runningboardd sees the processes of the whole Mac, so it gets only its own app's jobs, or it
would take another app's chronod for its own.

## System Integrity Protection

SkyRoom works with SIP on. macOS drops `DYLD_INSERT_LIBRARIES` for a program with SIP's file flag, the hardened runtime, `restrict`
in its signature or a `__RESTRICT` segment. The runtime's programs have none of these, nor do Xcode's Simulator builds.

An app signed with the hardened runtime ends with `DYLD_ROOT_PATH not set for simulator program`. One with library validation is
killed when SkyRoom's libraries load.
