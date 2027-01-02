# Checks

```bash
make check                                  # build everything, then run every check but the slow ones
make check SLOW=1                           # the slow ones too
make check CHECK="keychain apps"            # only these; a name that is no check picks those that contain it, as "mac-" does
make check CHANGED=1                        # only those that the changes since origin/main can break, uncommitted ones too
make check SLOW=1 RUNTIME=27.3,27.2,26.5    # everything on the first, and what isn't slow on the others
make check MAC=0                            # none of those that start macOS apps
make check RUNTIME=27.2,26.5                # on other installed iOS runtimes (a version or build), side by side
make check JOBS=2                           # at most this many at a time
make check CHECK=home REPEAT=10             # ten times in a row, to tell a flaky check from a broken one
make check CHECK=home BASE=1                # how often it fails here and on origin/main: five times on each, or REPEAT
make check CHECK=system TEST=test_fill      # only the tests with this in their name, of a check made of Python tests
tests/check.py -l                           # list them; the script takes the same options without building
```

`tests/check.py` exits 1 if a check fails, and prints why with the end of its output as soon as it does. Everything a check left is in
`build/check-results/<name>/` (`<name>-<runtime>/` if it ran on several runtimes, `<name>.<round>/` with `REPEAT`): its output, the
app's, a screenshot and a snapshot of the screen for a script that failed.
What a failure left goes to `build/failed-checks/<check or part>/`, and the run names the folder. The next run keeps the last 20 there.

A check that fails runs once more at once (`<name>.again/`). If it then passes, it is reported as `FLAKY`, "failed, then
passed", and doesn't fail the run. It still has a cause: look for it with `REPEAT`. `build/flaky-checks.log` keeps a line for each
time, with the date, the load and what the check said. From the sixth failure on nothing runs again, and all of them count as
failed.

A check that fails and says "cannot reach SkyRoom" is undecided: on an overloaded Mac the server may not answer, or not start. Of several
things that it says failed, each has to say so. The first five such checks run once more too. What stays `UNDECIDED`, also because `skyroom quit`
or `skyroom stop` took over a minute, makes `tests/check.py` exit 3 if nothing failed. Run those checks again once the Mac has less to do.
If they stay undecided, the server is broken.

A run that is interrupted sums up the checks that had ended and says how many had not. It exits 130, or 143 after a SIGTERM.

All runs on a Mac share its slots, one for each core and at most one for every 2 GB of memory, and a check takes one. A run takes two
thirds of them, unless `JOBS` says otherwise, so a short run needn't wait for a long one. Two suites at once take longer instead of
failing. A check's time limit starts when it has its slot.

The same check can run at the same time for another checkout, with the same `PROFILE`. So what a check looks for on the whole Mac,
such as a process, a notification or a file, has to have `$SKYROOM_DATA`, `$TMP` or `$$` in its name. What there is only
one of, such as the pointer, it takes with `lockf -k /tmp/skyroom-<what>.lock`, for only as long as it uses it.

`tools/check-on <host>` runs this checkout's checks on another Mac that you reach with ssh, uncommitted changes too. What
follows `--` runs here at the same time, and the results of both come at the end:

```bash
tools/check-on my-other-mac RUNTIME=26.5 -- RUNTIME=27.2
```

The copy there has no git, so `CHANGED=1` becomes a list of the files that differ here. For a copy that you make yourself:

```bash
rsync -rlpc --delete --exclude /build --exclude /.git ./ my-other-mac:copy/     # -a keeps old times, and make old binaries
(cd tests && python3 -c 'import check; print(*check.changed_files(), sep="\n")') | ssh my-other-mac 'mkdir -p copy/build; cat > copy/build/changed'
make check CHANGED=build/changed       # there
```

The longest checks start first, by the times of the last run in `build/check-times.json`.

`make check CHANGED=1` picks for each file that you changed:

- in `src/`, `include/` and elsewhere, the checks whose `covers=` names it, slow ones too, and after a change in `src/` a few basic ones.
- in `tests/`, the checks that use it, slow ones only if no other does.
- `doc-links` for any file, because it reads them all.
- the default checks for a file that none covers. `tests/check.py --changed -l` lists what it picks.

It says when only a whole folder in `covers=` matches a file, though others in that folder are named: name it in the check that
tests it.

With `MAC=0` too, the end of the run names the macOS checks that it picked and left out, with the command that runs them.

A check that can't run here (no network) is reported as skipped, with the reason.

The checks run in a SkyRoom of their own, with its own socket, data directory and log in a temporary directory, headless and
muted. So they don't touch a SkyRoom you use, nor this checkout's `tools/sandbox`. When they are done, nothing of that SkyRoom may
still be running: a process that outlives it fails the run.

`tools/runtime-names [version or build ...]` lists missing names from `src/sim` and `src/script` on all or selected installed
iOS runtimes. It caches strings per build in `~/Library/Caches/SkyRoom/runtime-names`. A name can exist on a different class.
Only gaps listed for that version in `tools/runtime-names.txt` pass the check.

SkyRoom replaces methods of iOS and macOS (`src/sim/common/hook.h`). One that is gone, or takes its arguments another way, is left
alone, `skyroom run` and `skyroom status` tell of it, and it fails the run too. So run all checks on a new system first. What an older
iOS never had is no such gap: the code asks for it before it replaces anything, and `tools/runtime-names.txt` lists it.

Three variables make a longer or a stricter run:

```bash
LAUNCHES=200 make check CHECK=stress        # 200 launches in a row instead of 20
SANDBOX=1 make check                        # every app confined (reference.md#sandbox, which says what fails then)
MOUSE=1 make check CHECK=mac-user-drag      # drags a real window with the real pointer: only on a Mac that nobody uses
```

## Adding a check

Drop one file in `tests/checks/`. Its name is the check's name, its kind is what the extension says:

| File | What it is | Passes when |
|---|---|---|
| `name.js` | A script for `skyroom eval` ([scripting.md](scripting.md)). The app is launched before it and quit after it | it doesn't throw, and the app is still running |
| `name.sh` | A shell script (zsh, or what its `#!` line says) | it exits 0 |

A `.sh` check that exits 77 is skipped, its last line of output being the reason.

Options go on `check:` lines in a comment near the top (`// check: app=SUI timeout=180`, `# check: own-server`):

| Option | Effect |
|---|---|
| `app=Name` | `.js`: the app in `build/apps` to run it in |
| `args="-a b"` | Launch arguments for the app |
| `env=NAME=value` | An environment variable, repeatable. Variables that SkyRoom itself reads (`SKYROOMD_*`) need `own-server` |
| `timeout=120` | Seconds before it counts as failed |
| `needs=network` | Skipped without it |
| `min=26.0` | Skipped on an older iOS runtime |
| `own-server` | A SkyRoom of its own: for a check that stops, kills or configures SkyRoom |
| `own-server=a,b` | A SkyRoom of its own for these parts only: for those that change what a whole SkyRoom shares, such as the location, or that start SpringBoard, of which iOS 26.5 bears one at a time |
| `parts=classes` | A check made of Python tests: each class runs on its own, a long one in chunks, as `<check>-<class>-<chunk>` |
| `parts=a,b` | `.sh`, `.js`: it runs once for each part at the same time, with the part's name in `PART`. |
| `slow`, `slow=a,b` | It, or these parts, run only with `SLOW=1`, by name, or when a file changes that they cover. With `SLOW=1` they run only on the first of several runtimes, also those that you name |
| `any-runtime`, `any-runtime=a,b` | It, or these parts, launch no iOS app, and run once however many runtimes `RUNTIME` names |
| `macos`, `macos=a,b` | It, or these parts, start a macOS app. A check that starts one in its `PROFILE` without this option fails |
| `covers=src/a/,src/b/c` | What `CHANGED=1` runs it for: paths that start with one of these. `covers=part:src/a/` for one part, and a slow part has only its own |

A shell script has `skyroom` on its `PATH`, talking to the checks' SkyRoom, and these variables: `APPS` and `TESTS` (`build/apps`,
`build/tests`), `ROOT` (the checkout), `TMP` (a directory of its own, deleted afterwards), `PROFILE` (a
profile name of its own: pass it to `skyroom run -p`), `RUNTIME_VERSION`, `SKYROOM_DATA` and `SKYROOMD_LOG`.

The Mac may be busy with other work. Wait for a condition, never for a time; actions and assertions in scripts wait 20 s.
