# The hub: everything that runs

Agents forget to stop what they started. `simrun hub` (Window > Hub, ⌘1, or Hub in the launcher's toolbar) shows it all in one
window, whoever started it:

- every booted simulator, those of other device sets too, such as Xcode's test clones and previews
- the apps of every SimRun on this Mac. Each checkout's `tools/sandbox` has a SimRun of its own, which the others' launchers don't
  show.

A card has the app's or simulator's screen, whether it is in use or for how long nobody has used it, the program and the folder
with its git branch that it belongs to, its memory, and whether it has a window. The dot is green for what is in use and orange
for what is left behind.

- **Open** shows it. An app without a window gets one; a simulator opens in Xcode's Device Hub.
- **Quit** or **Shut Down** ends it. The card says so at once and goes when the app has gone. If that takes too long, the button
  becomes Force Quit. A simulator that a program is using right now asks first.
- **Quit SimRun** ends a whole SimRun with its apps, also one that hangs.
- **Stop Unused** ends everything left behind, after a list of what that is.

⌘F searches apps, devices, agents and branches. The arrow keys select a card, Return opens it and Delete stops it. A card's
context menu has its log, its folder and its process ID or UDID.

`simrun list --all` prints the same as text, with `--json` for scripts.

## What counts as left behind

Something without a window that nobody has used for 15 minutes. Never:

- an app that a `simrun run` is waiting for, or any app of a SimRun too old to say so
- any simulator while Simulator or Device Hub is open, which may be showing it.

SimRun knows when an app was last used. A simulator doesn't say, so the hub goes by its boot, the start of its newest app, and
programs with its UDID or `name=<its name>` in their arguments, such as `simctl` and `xcodebuild`. It sees only those that run
while it looks. A simulator that someone uses in another way can look unused.

Stop Unused looks once more after you confirm, and leaves alone what has been used meanwhile.

## What to know

- **Nothing is registered.** SimRuns are found by the socket they listen on, simulators by their `launchd_sim`
  (`src/host/running`). So nothing goes stale after a crash.
- **The process table decides what runs.** The hub reads it every second, which can't hang. What has ended is gone from it,
  whatever a SimRun or `simctl` says. SimRuns announce a new app with a Darwin notification (`dev.simrun.changed`), and are asked
  every 5 s besides, for older ones that don't.
- **One that hangs holds up nothing.** Each SimRun and each picture is asked on its own, with a timeout. A SimRun that doesn't
  answer keeps its apps in the list, marked as such.
- **Simulators' screens** come from CoreSimulator, the private framework under `simctl` (`hub/simdevice.m`).
  `simctl io screenshot` takes 0.2 s of CPU, and hangs for 45 s while the simulator shuts down.
- **An ended app's card stays for 8 s**, and the same app started again in the same profile and folder takes it over. So cards
  don't jump when an agent relaunches its app.
- **A covered or closed hub does nothing.** A SimRun that ran without a window goes back to that when its hub closes.
- **Looking doesn't count as using.** Headless apps that nobody uses are still quit after 30 minutes
  ([cli.md](cli.md#launching)). Simulators are never shut down on their own.
- Quitting Device Hub shuts down every booted simulator, not just the one it shows.

## Working on it

`build/tests/hubtest draw <dir>` draws the window with made-up contents to pictures, light and dark, without showing it.
`build/tests/hubtest watch -all YES` prints what the hub sees and when. To press buttons it has to be told which SimRun
(`-socket`) or simulators (`-simulators <prefix of their names>`) are yours, and sees no others then.
