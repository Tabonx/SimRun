# The runs on this Mac

Open SimRun, choose Show All Runs (⌥⌘O) in a run's window or the menu bar, or use `simrun hub`.
It is a window of the [interface](architecture.md#two-processes), so closing it or quitting SimRun ends no run.
All Runs shows the apps of every SimRun, including checkouts using `tools/sandbox`, then booted simulators.
Pick a checkout in the sidebar or search (⌘F) by app, branch, profile or device.
The checkout stays selected even while its last run restarts.

- Click to select. Double-click or press Return to open a run. Closing either window leaves it running.
- Toggle the inspector (⌥⌘I) for the full profile, device, memory, process and last log lines.
  Select several runs to see their total memory.
- Delete quits the runs it can and lists any it skipped.
  SimRun asks once if an agent has used a run in the last 15 minutes,
  a command waits for it or a program is using a selected simulator.
- Ended shows the latest 50 across the servers the overview has seen and every crash among your own runs that are still kept, crashes first.
  Open an entry for its reason and crash report, when available. That also takes the crash's mark from the menu bar item.
  If a server disappears, the last output helps sort the run. Its end time is unknown.

An older server that can't identify individual launches can list runs only.
A server that stops answering keeps its last known runs dimmed.
Force Quit ends the whole server, including any runs that started since its last answer.

## Apps

Apps in the sidebar lists the apps that have run and those Xcode has built. An app's page has its runs, its builds by checkout
with their time and configuration, its profiles, its saved states and its Watch app.

- Run starts the newest build in the profile Default with the options kept for it, a build's own Run starts that one.
- Run With… asks first: build, profile, device, system, the data to start with and
  [more](architecture.md#the-server). A profile has one run at a time. If it is in use, the sheet opens that run or takes a
  new profile. Starting with no data or a saved state asks once before it replaces data.
- Run App… (⌘N) finds a build by app or checkout. An `.app` dropped on the window or on SimRun's icon, or opened with SimRun, just runs.

## Unused

Review Unused lists runs that nobody is watching or has used for 15 minutes.
A command waiting for a run keeps it out of the list.
When a whole checkout is unused, expand its line in All Runs or use Quit All.
Both actions that quit unused runs ask the servers again and keep runs that someone has started using.

Simulators start unchecked. Their use is an estimate based on boot time, app launches and processes
seen with their UDID or device name. None count as unused while Simulator or Device Hub is open.
Opening a simulator uses Xcode's Device Hub. Quitting Device Hub shuts down every booted simulator.

## Where the list comes from

`running` discovers sockets and simulator processes. While the overview is visible, `hub/watch` checks
the process table every second, asks servers on `dev.simrun.changed` and every five seconds,
and requests pictures only for visible cells. Looking doesn't count as use.
Ended reads [run records](architecture.md#runs-and-their-windows) beside each server's log.
The overview remembers those folders so the records survive a server restart.

For scripts, `simrun list --all --json` lists running apps and simulators.
