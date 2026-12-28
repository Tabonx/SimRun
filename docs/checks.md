# Checks

```bash
make check                                  # build everything, then run every check
make check CHECK="keychain apps"            # only those whose name contains one of these
make check CHANGED=1                        # only those that the changes since origin/main can break, uncommitted ones too
make check RUNTIME=27.2,26.5                # on other installed iOS runtimes (a version or build), side by side
make check JOBS=2                           # at most this many at a time
make check CHECK=home REPEAT=10             # ten times in a row, to tell a flaky check from a broken one
make check CHECK=system TEST=test_fill      # only the tests with this in their name, of a check made of Python tests
tests/check.py -l                           # list them; the script takes the same options without building
```

It exits 1 if a check fails, and prints why with the end of its output as soon as it does. Everything a check left is in
`build/check-results/<name>/` (`<name>-<runtime>/` with several runtimes, `<name>.<round>/` with `REPEAT`): its output, the
app's, a screenshot and a snapshot of the screen for a script that failed.

A check that fails runs once more at once (`<name>.again/`). If it then passes, it is reported as `FLAKY`, "failed, then
passed", and doesn't fail the run. It still has a cause: look for it with `REPEAT`. From the sixth failure on nothing runs
again, and all of them count as failed.

All runs on a Mac share three slots for every two cores, for checks also wait, and a check takes one. So two suites at once
take longer instead of failing. A check's time limit starts when it has its slot.

`tools/check-on <host>` runs this checkout's checks on another Mac that you reach with ssh, uncommitted changes too. What
follows `--` runs here at the same time, and the results of both come at the end:

```bash
tools/check-on my-other-mac RUNTIME=26.5 -- RUNTIME=27.2
```

The longest checks start first, by the times of the last run in `build/check-times.json`. A script (`.js`) counts for a fifth more: it mostly waits, and at the end it would leave the Mac idle.

`CHANGED=1` is for iterations; run all of them before the last commit. `AFFECTS` in `tests/check.py` says which checks a
folder can break, and a path that isn't there runs every check. Add a new folder to it only when you know what uses it.
`tests/check.py --changed -l` lists them.
A check that can't run here (no watchOS runtime, no network) is reported as skipped, with the reason.

The checks run in a SimRun of their own, with its own socket, data directory and log in a temporary directory, headless and
muted. So they don't touch a SimRun you use, nor this checkout's `tools/sandbox`. When they are done, nothing of that SimRun may
still be running: a process that outlives it fails the run.

`tools/runtime-names [version or build ...]` lists missing names from `src/sim` on all or selected installed iOS runtimes.
It caches strings per build in `~/Library/Caches/SimRun/runtime-names`. A name can exist on a different class.
Only gaps listed for that version in `tools/runtime-names.txt` pass the check.

SimRun replaces methods of the runtime (`src/sim/common/hook.h`). One that is gone, or takes its arguments another way, is left
alone and written to `hooks.log` in the data directory, and that fails the run too. So run all checks on a new iOS runtime
first.

Two variables make a longer or a stricter run:

```bash
LAUNCHES=200 make check CHECK=stress        # 200 launches in a row instead of 20
SANDBOX=1 make check                        # every app confined (isolation.md, which says what fails then)
```

## Adding a check

Drop one file in `tests/checks/`. Its name is the check's name, its kind is what the extension says:

| File | What it is | Passes when |
|---|---|---|
| `name.js` | A script for `simrun eval` ([scripting.md](scripting.md)). The app is launched before it and quit after it | it doesn't throw, and the app is still running |
| `name.sh` | A shell script (zsh, or what its `#!` line says) | it exits 0 |
| `name.m` | A test program for the Simulator, built with `-fmodules` (importing a framework links it) and run with `simrun run` | it exits 0 |

A `.sh` or `.m` check that exits 77 is skipped, its last line of output being the reason.

Options go on `check:` lines in a comment near the top (`// check: app=SUI timeout=180`, `# check: own-server`):

| Option | Effect |
|---|---|
| `app=Name` | `.js`: the app in `build/apps` to run it in |
| `args="-a b"` | Launch arguments for the app or program |
| `env=NAME=value` | An environment variable, repeatable. Variables that SimRun itself reads (`SIMRUND_*`) need `own-server` |
| `timeout=120` | Seconds before it counts as failed |
| `needs=watchos,network` | Skipped without them |
| `min=26.0` | Skipped on an older iOS runtime |
| `own-server` | A SimRun of its own: for a check that stops, kills or configures SimRun |
| `own-server=a,b` | A SimRun of its own for these parts only: for those that change what a whole SimRun shares, such as the location, or that start SpringBoard, of which iOS 26.5 bears one at a time |
| `parts=4` | A check made of Python tests: its classes run in that many groups at the same time |
| `parts=a,b` | `.sh`, `.js`: it runs once for each part at the same time, with the part's name in `PART`. |

A shell script has `simrun` on its `PATH`, talking to the checks' SimRun, and these variables: `APPS` and `TESTS` (`build/apps`,
`build/tests`), `CHECKS` (`build/checks`), `ROOT` (the checkout), `TMP` (a directory of its own, deleted afterwards), `PROFILE` (a
profile name of its own: pass it to `simrun run -p`), `RUNTIME_VERSION`, `SIMRUN_DATA` and `SIMRUND_LOG`.

The Mac may be busy with other work. Wait for a condition, never for a time; actions and assertions in scripts wait 20 s.
