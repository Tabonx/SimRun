# Keeping an app out of the Mac's files

Apps run as you, so by default an app reaches every file you do, as in Apple's Simulator. `simrun run --sandbox` (or
`SANDBOX=1`, or Run With… ▸ Shared with the Mac ▸ Files) confines one to what a phone would give it. `simrun test --sandbox`
does so to tests.

| | With `--sandbox` |
|---|---|
| Its data container, `/dev` | read and write |
| What apps share in the simulated device's data: the default profiles' app groups and keychain file, the display's metrics | read and write |
| Other apps' containers and profiles | nothing |
| `/Users`, `/Volumes`, `/tmp`, `/var/folders` | nothing, but whether a path exists |
| The rest of the Mac: the system, the runtime | read |
| Files the user picks in a file picker | read and write |
| Files named in the app's arguments, `--mic`, `--camera`, `--insert`, `--replay`; the products of tests | read |
| The recording named in `--record` | read and write |
| Files named in `simrun addmedia`, `widgets -o` and `store use` | read and write, until the command ends |
| Unix sockets in the folders above, such as SimRun's own or Docker's | nothing |
| The network, SimRun's services | as without |
| Signals | only to itself and the processes it started |

Its helpers (the shader compiler, web views' processes) are its children and are confined with it. The simulated daemons are
not: they serve every app.

## How it works
A process can only sandbox itself, and SimRun's libraries are loaded before the app's code could. So SimRun starts `simbox`
(`src/host/simbox`), which applies the profile and becomes the app with `execve`; the pid stays. `SRIsolation`
(`src/host/simrund/isolation`) writes the profile. dyld would apply the app's `DYLD_` variables to `simbox` too, so they travel
as `SIMBOX_DYLD_`.

A picked file comes with a sandbox extension, a token that the docpicker module exchanges for access
([docpicker.md](docpicker.md)).

It needs no entitlement and works with SIP on.

## Limits
- The runner of UI tests can reach SimRun, which starts the app it tests, so it could start others unconfined.
- The default profiles' app groups and keychain file are not divided by app: a confined app can read another app's group
  container, also from a profile of its own.
- A program that writes where a phone has nowhere to write, such as `/tmp`, fails with `Operation not permitted`.
- To see what an app was refused: `/usr/bin/log show --last 5m --predicate 'sender == "Sandbox" AND eventMessage CONTAINS "MyApp"'`.

The `isolation` check ([checks.md](checks.md)) covers the table. `SANDBOX=1 make check` confines the other checks' apps too, but no Watch app; two
fail then, as they should: `isolation`, which first shows what an unconfined app reaches, and `camera`, which writes to `/tmp`.
