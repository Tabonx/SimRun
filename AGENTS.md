# Code style

- Always use braces around control-flow bodies (`if`, `else`, `for`, `while`, and `do`), even for a single statement. Conventional `else if` chains are allowed.
- `make format` formats the lines you changed, but not macro definitions and JavaScript. Follow the rules there by hand.
- Put each statement on its own line.

# Working on SimRun

- Build with `build-slot make core`.
- Try a change with `tools/try <App> [script.js | -e 'js']`, not a script of your own. `--base` tries the same on `main`.
- Do anything else through `tools/sandbox` (same arguments as `simrun`) with `--headless --mute`, and stop it afterwards. Never touch a SimRun outside it: that one is in use.
- Run long commands in the background and let the harness report their end. Never poll a log.
- Before the last commit run `make check CHANGED=1`, which picks what your change can break and takes a build slot by itself. The full `make check SLOW=1` runs on `main` after merges. A new behavior brings a check: one file in `tests/checks/` (docs/checks.md).
- To see whether a check is flaky, add `CHECK=<name> REPEAT=10`. `TEST=<name>` runs a single test of a check made of Python tests.
- After a merge into `main` passes its checks, run `tools/publish` there. Agents use only the published version, so never give them the path of a checkout.
- The Simulator is the reference. Compare against a device you created yourself, name it `simrun-<topic>`, and delete it afterwards.
- A claim about UIKit's or a daemon's behavior needs evidence: a disassembly, a trace, or a value read from the real Simulator.
- Describe a command once, in its usage text. Change docs and the skill only when a fact in them became false.
