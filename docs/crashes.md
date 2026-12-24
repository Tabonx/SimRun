# When an app crashes

`simrun run` prints why the app died, after the app's own output, then exits with its status (128 + the signal):

```
simrun: Hello [com.example.hello] (pid 4711) crashed: Segmentation fault: 11
EXC_BAD_ACCESS SIGSEGV KERN_INVALID_ADDRESS at 0x0000000000000000
SIGNAL 11: Segmentation fault: 11

thread 0 (com.apple.main-thread):
  0   Hello                     ReadNull + 20
  …
full report: ~/Library/Logs/DiagnosticReports/Hello-….ips
```

The same text is kept, whoever launched the app, and `simrun crash` prints it, also when SimRun has quit:

| Command | Prints |
|---|---|
| `simrun crash` | the last crash |
| `simrun crash <pid \| app>` | that app's last one (its name, a prefix of it, or its bundle ID) |
| `simrun crash --list` | every one kept, the newest first |

The files are the newest 50 in `crashes/` next to SimRun's log (`~/Library/Logs/SimRun/crashes`, or beside `SIMRUND_LOG`).
`simrun eval` and the other commands say so when the app they are asked about has crashed.

## Where it comes from
- **The backtrace** is macOS's: ReportCrash symbolicates simulator processes too, and SRCrash (`src/host/simrund/crash`) waits
  for its report on the app's pid. That took 0.5 s on an idle Mac and 40 s on a very busy one. SimRun gives up after 20 s,
  or once macOS has finished the reports it began by then. It writes five at a time and drops what crashes meanwhile.
- **macOS stops at 25 reports** for one executable name. After that SimRun can only say so. Run the app under another name, or
  under lldb, to see the backtrace.
- **An exception** is shown where it was thrown rather than where the app aborted. Its reason is on the app's stderr: macOS's
  report leaves it out for simulator processes.
- **The last 20 lines of output** are included when SimRun has them: for detached apps, those launched from the launcher and
  Watch apps. With a plain `simrun run` the app writes straight to the terminal, so they are just above.
- **Logger and os_log messages** go nowhere under SimRun, not even to the Mac's log, as there is no logd. Run the app with
  `OS_ACTIVITY_DT_MODE=1` to get them on stderr with the rest.

## What counts
Any signal but SIGTERM, SIGINT, SIGHUP and SIGPIPE; SIGKILL unless SimRun sent it. macOS writes no report when something
else kills the app.
An app that calls `exit` hasn't crashed, whatever its status.

The `crash` check ([checks.md](checks.md)) covers this.
