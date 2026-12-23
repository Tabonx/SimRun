# The hub: everything that runs

Agents forget to stop what they started. `simrun hub` (Window > Hub, ⌘1) shows it all in one window, whoever started it:

- the apps of every SimRun on this Mac. Each checkout's `tools/sandbox` has a SimRun of its own, which the others' launchers don't show
- every booted simulator, those of other device sets too, such as Xcode's test clones and previews.

Each has its screen, how long it runs, how long nobody has used it, its memory, the program that started it and the
folder with its git branch. Open shows it, Quit or Shut Down ends it. Quit SimRun ends a whole SimRun with its apps, also
one that hangs.

`simrun list --all` prints the same as text, with `--json` for scripts.

## What to know

- **Nothing is registered.** SimRuns are found by the socket they listen on, simulators by their `launchd_sim`
  (`src/host/running`). So nothing goes stale after a crash.
- **Looking doesn't count as using.** Headless apps that nobody uses are still quit after 30 minutes
  ([cli.md](cli.md#launching)). Simulators are never shut down on their own: SimRun can't tell whether someone needs them.
- **A simulator doesn't know who booted it.** The hub names a program only while its `simctl` or `xcodebuild` is running.
- **Open on a simulator** opens Xcode's Device Hub. Quitting Device Hub shuts down every booted simulator, not just that
  one.
- The window looks again every 2 s while it is visible, at simulators' screens every 8 s.
