# The command line for agents

`simrun` is what coding agents drive SimRun with: from a shell, or as MCP tools (`simrun mcp`). No command waits
without a limit, and each says why it failed. [reference.md](reference.md#command-line) lists every command,
[scripting.md](scripting.md) describes scripts, and the skill (`skills/simrun`) teaches agents the flow.

```bash
simrun run --detach --headless --mute --clock jump --wait-for "Sign In" MyApp.app
simrun eval MyApp --snapshot 'await app.getByText("Sign In").tap()'
simrun logs MyApp
simrun relaunch MyApp       # after a rebuild
simrun quit MyApp
```

`--clock jump` skips the time in which the app only waits. [determinism.md](determinism.md#on-a-clock-that-jumps) says when
to leave it out.

## Launching

`simrun run` belongs to its terminal: the app's output goes there and the app ends with it. With `--detach` the app
belongs to SimRun.

- It returns once the app has drawn its first frame and takes scripts, and with `--wait-for` once that element is on
  screen.
- An element is a text, or a locator as in a script (`getByRole("button", { name: "Save" })`).
- `--timeout` (60 s) covers all of it. An app that has drawn nothing by then is quit. One that runs but doesn't show
  the element stays, to be looked at.
- If the app exits first, the error has the reason, the end of its log and, after a crash, where it crashed
  ([crashes.md](crashes.md)).
- A setting there is not (`--set`) is a `launch_failed` that lists those there are.
- If the client goes away before the app is usable, the app is quit. It can be launched again at once.
- A detached app doesn't run twice in one profile, nor does another build with its bundle ID. `relaunch` takes the place of a running
  copy, or starts one that has exited, with its arguments, environment and options.

The app doesn't need its window: closing it leaves the app running, and `simrun show` opens it again. Without `--headless` the
window opens in front for a person in a terminal, and behind the others for an agent. There a person only looks until they choose
**Take Over**; commands work either way.

An app that nobody has used for 30 minutes is quit: no command was given to it, no script ran in it and no one clicked or typed
in it (`SIMRUN_APP_IDLE`, in seconds, 0 for never; a person can switch it off in the Settings). The next command says so, and `relaunch` starts it again. Not while its
`simrun run` still waits for it, nor while a person watches it and for 5 minutes after. A window that an agent opened counts
once a person has brought it to the front.

With `--while <pid>` the app is quit as soon as that process ends, however it does. A script passes itself: `--while $$`.

The app's stdout and stderr go to `apps/<app>[-<profile>].log` next to SimRun's own log, from the start at each launch.
Once the app is launched again there, `simrun logs` with the old pid says that the log is gone, and why that run ended.
`simrun logs` prints its end, also after the app has exited, and then why it did. A line is there as soon as the app has
printed it: C would keep back what goes to a file until 4 kB are full, so `app.dylib` has stdout written line by line. That
takes 2 to 3 µs a line.

## Exit statuses

| Status | `error.code` | |
|---|---|---|
| 0 | | done |
| 1 | `script_failed`, `no_log`, `no_crash`, `no_such_state`, `failed` | a script threw, two pictures differ (`diff`), or something else went wrong |
| 2 | `usage` | wrong arguments |
| 3 | `not_running` | SimRun isn't running |
| 4 | `no_such_app`, `ambiguous_app` | no running app matches, or several do |
| 5 | `timeout` | out of time |
| 6 | `app_exited` | the app exited or crashed, or had already |
| 7 | `launch_failed`, `already_running` | it couldn't be started |
| 8 | `needs_relaunch` | `reload`: the change needs a build and a relaunch, and the app isn't from `simrun build` |

`simrun run` without `--detach` exits with the app's status.

## --json

Every command but `mcp` takes `--json` (`run` only with `--detach`) and prints one object on stdout. `test` prints one for each test and a summary. `inspect --watch`
and `logs -f` go on until they are ended, so they don't.

| Command | Fields |
|---|---|
| `run --detach`, `relaunch` | an app, with `launchMs` |
| `list` | `apps`: apps; with `--all` ([hub.md](hub.md)) `servers`: `pid`, `socket`, `folder`, `memory`, `apps`, `error`, and `simulators`: `udid`, `name`, `runtime`, `deviceSet`, `apps`, `runningSeconds`, `memory`, `owner`, `folder` |
| `build` | `status` (`succeeded`, `failed`), `ms`, `diagnostics`: `kind`, `message`, `path`, `line`, `column`, `output`: what failed tools said, `products`: the folder, and if it took `xcodebuild`: `xcodebuild` (why), `log` |
| `reload` | `files`, `ms`, `compilerMs`, `changed`, `needRelaunch`, `startOver`; if it built and started the app again `relaunched`: an app, `because`: the reasons, `buildMs`, `diagnostics` |
| `eval` | `value`, `console`: lines, `warnings`, `snapshot` with `--snapshot`, `recording` (`video`, `sheet`, `frames`, `seconds` or `error`) with `--video` or `--sheet` |
| `crash` | `crash`: `time`, `summary`, `text`, `path`; with `--list` `crashes`, those of every one kept |
| `logs` | `log`: its path, `lines`, `app`, `exit` if the app has exited |
| `quit` | `quit` |
| `screenshot` | `path` |
| `diff` | `changed`, `regions`: `x`, `y`, `width`, `height` (points), `pixels`, `most` (the clearest difference, of 255), `carets`: the same |
| `pick` | `chosen`: paths, `cancelled`; without paths `picker`: what the open one takes, or null |
| `inspect` | `layers`; with `--at` those at the point, each with its `screen` frame, and `elements`, unless the app doesn't answer |
| `state save`, `restore`, `import`, `delete` | `id` (the bundle ID), `name`, `profile`, `savedAt`; with `restore --relaunch` an app |
| `state list` | `states`: the same |
| `capture` | `folder`, `sheets`, `pictures`: `name`, `state`, `device`, `settings`, `picture`, `moving`, `error`, `changes`, `new`, `notes`; `failed`, `changed`, `seconds` |
| `profiles` | `apps`: `id`, `profiles` |
| `profiles delete` | `deleted` |
| `runtimes` | `runtimes`: `name`, `platform`, `version`, `build`, `root`, `current` |
| `devices` | `devices`: `name`, `identifier`, `width`, `height` (pixels), `scale`, `default` |
| `openurl`, `push`, `notifications tap` | an app, if it was launched for it |
| `notifications` | `permission`, `badge`, `pending` and `delivered`: `id`, `title`, `body`, `next` or `date` |
| `privacy` | each service: `allowed`, `denied`, `limited`, `not asked` or `only while in use` |
| `skill` | `path`, `text` |
| `status` | `running`, `app` (the SimRun.app this `simrun` belongs to), `pid`, `runtime`, `appCount` |
| `remote` | `enabled`, `port`, `link`, `localLink`, `viewers` |

- **An app** has `pid`, `name`, `executable`, `path`, `bundleID`, `profile`, `device`, `runtime`, `headless`, `ready`,
  `owner` (the program that ran simrun), `folder`, `runningSeconds`, `unusedSeconds`, with `list --all` `memory` (bytes) and,
  if it was detached, `log`. `ready` is false until the app has drawn its first frame, and stays so for one that never
  draws: wait for it with a limit.
- **A failure** has `error`: `code`, `message`, and where they apply `app` (it is still running), `log`, `logTail` and
  `exit`. What a script printed before it failed is there too.
- **An exit** has `reason`, `pid`, `process`, `status` or `signal` and, after a crash, `why` in a line, `where` (file and
  line), `backtrace` and `report`, as far as they are known.

## Screenshots

`simrun screenshot` saves the screen at its own size. With `--scale 1` a picture has one pixel per point: it costs an agent
a ninth of the tokens, and a position in it is what `app.tap(x, y)` takes. The file's density says the scale.

`simrun diff before.png after.png` says whether two of them show the same, and lists the places that changed, in points,
the largest first. It exits 0 if nothing changed, 1 if something did and 2 if they can't be compared.

- It compares one pixel per point. A place has changed if a pixel differs by more than 16 %, or if a line 40 points long or a
  block of 5 by 5 differs by more than 5 %. What the scaler and antialiasing move about stays below that.
- The status bar, the home indicator and a blinking caret don't count. A caret that was left out is listed, because a lone
  `|` in large type looks the same.
- `--ignore x,y,width,height` leaves out more. `--exact` leaves out nothing else and compares every pixel, with a tolerance of 4 of 255.
- `-o changes.png` saves the second picture, dimmed, with the changes in red.

Any PNG will do, but SimRun's own are read faster: `src/host/png` writes strips of rows that can be read at the same time. On
an M-series Mac a screenshot takes 9 ms and a comparison 10 ms, from the start of the process to its end.

## simrun mcp

A [Model Context Protocol](https://modelcontextprotocol.io) server on stdin and stdout, in the same binary. A client
starts it as the command `simrun` with the argument `mcp`; for Claude Code: `claude mcp add simrun -- simrun mcp`.

The tools are `launch`, `relaunch`, `snapshot`, `tap`, `type`, `press_key`, `swipe`, `screenshot`, `eval`, `logs`,
`pick_files`, `save_state`, `restore_state`, `system`, `list_apps` and `quit`. `system` has iOS do something to an app
([system.md](system.md)).

- Actions return the screen after them as text, so an agent needs no second call to see what happened.
- `app` defaults to the app launched last in the session.
- Apps launch without a window and muted, unless `visible` is set.
- Screenshots have one pixel per point, so a position in the image is where `tap` taps. `scale: 3` shows detail.
- `launch` takes the options that make runs repeat, and `save_state` and `restore_state` keep an app's data
  ([determinism.md](determinism.md)).
- Calls run one after another, in the order they came. `notifications/cancelled` stops a call, and with it its script
  or launch.
- When the client closes stdin or ends the server with a signal, the apps it launched without a window are quit. After
  SIGKILL they stay.

## Tests

`make check CHECK=cli` ([checks.md](checks.md)) runs `tests/cli`, in this checkout's sandbox. FailTest
(`tests/apps/failtest`) is an app that exits, crashes or never draws, as its argument says.

The official inspector is a second MCP client to try:

```bash
npx @modelcontextprotocol/inspector --cli $PWD/tools/sandbox mcp --method tools/list
```
