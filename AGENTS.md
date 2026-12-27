# Code style

- Always use braces around control-flow bodies (`if`, `else`, `for`, `while`, and `do`), even for a single statement. Conventional `else if` chains are allowed.
- `.clang-format` enables `InsertBraces` for C/Objective-C. The formatter skips macro definitions and JavaScript, where the same braces rule must be followed manually.
- Put each statement on its own line.

# Working on SimRun

- Build with `build-slot make -j4 core`. A new worktree starts faster with `cp -Rc ~/Developer/simrun/vendor .`.
- Run everything through `tools/sandbox` (same arguments as `simrun`). It gives this checkout its own server, data and log. Never stop, quit or script a SimRun outside it: that one is in use.
- Always run apps with `--headless --mute`. Stop the sandbox when you are done.
- While you work, `build-slot make check CHANGED=1` runs only what your change can break. Run `build-slot make check` before the last commit. A new behavior brings a check: one file in `tests/checks/` (docs/checks.md).
- To see whether a check is flaky, add `CHECK=<name> REPEAT=10`. `TEST=<name>` runs a single test of a check made of Python tests.
- After a merge into `main` passes its checks, run `tools/publish` there. Agents use only the published version, so never give them the path of a checkout.
- The Simulator is the reference. Compare against a device you created yourself, name it `simrun-<topic>`, and delete it afterwards.
- A claim about UIKit's or a daemon's behavior needs evidence: a disassembly, a trace, or a value read from the real Simulator.
- Update the matching file in `docs/` and `skills/simrun/` when behavior or a command changes.
