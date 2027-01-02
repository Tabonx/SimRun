# Code style

- Always use braces around control-flow bodies (`if`, `else`, `for`, `while`, and `do`), even for a single statement. Conventional `else if` chains are allowed.
- Put each statement on its own line.
- Write the rest like the code around it. No formatter knows this style.

# Working on SkyRoom

- Build with `make core`.
- Try a change with `tools/try <App> [script.js | -e 'js']`, not a script of your own. `--base` tries the same on `main`.
- Do anything else through `tools/sandbox` (same arguments as `skyroom`) with `--headless --mute`, and stop it afterwards. Never touch a SkyRoom outside it.
- Run long commands in the background and let the harness report their end. Never poll a log.
- Before the last commit run `make check CHANGED=1`, which picks what your change can break. The full `make check SLOW=1` with every installed iOS runtime in `RUNTIME=` runs on `main` after merges. A new behavior brings a check: one file in `tests/checks/` (docs/checks.md).
- To see whether a check is flaky, add `CHECK=<name> REPEAT=10`, and `BASE=1` to count on `main` too. `TEST=<name>` runs a single test of a check made of Python tests.
- After a merge into `main` passes its checks, run `tools/publish` there. Agents use only the published version, so never give them the path of a checkout.
- The Simulator is the reference. Compare against a device you created yourself, name it `skyroom-<topic>`, and delete it afterwards.
- A claim about UIKit's or a daemon's behavior needs evidence: a disassembly, a trace, or a value read from the real Simulator.
- Describe a command once, in its usage text. Change docs and the skill only when a fact in them became false.
