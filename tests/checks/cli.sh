#!/bin/zsh -f
# check: own-server timeout=400 parts=classes
# check: covers=Diff:src/host/png/,src/host/simrun/diff covers=Screenshot:src/host/png/,src/host/simrund/session/screenshot covers=Skill:src/host/simrun/skill.m,skills/
# check: covers=Launching:src/host/simrun/client,src/host/simrun/launch.m,src/host/simrund/server/launch.m,src/host/simrund/server/clients.m
# check: covers=Launching:src/host/simrund/server/detached.m,src/host/simrund/session/,src/host/simrund/device/
# check: covers=Exits:src/host/simrun/client,src/host/simrun/crash.m,src/host/simrund/crash/,src/host/simrund/server/record.m
# check: covers=Exits:src/host/simrund/server/clients.m
# check: covers=Names:src/host/simrun/client,src/host/simrun/simrun.m,src/host/simrund/server/lookup.m,src/host/simrund/apps/
# check: covers=WhichRun:src/host/simrund/server/lookup.m,src/host/simrund/server/record.m
# check: covers=Interface:src/host/simrun/simrun.m,src/host/simrun/set.m,src/host/simrun/state.m,src/host/simrund/server/,src/host/simrund/run/
# check: covers=Interface:src/host/simrund/interface/
# check: covers=Server:src/host/simrun/client,src/host/simrund/server/main.m,src/host/simrund/server/simrund.m,src/host/simrund/server/clients.m
# check: covers=Scripts:src/host/simrun/eval.m,src/host/simrund/session/scriptrun,src/sim/shims/app/script/
# check: covers=FirstScript:src/sim/shims/app/script/script.m,src/sim/shims/app/script/ax,src/sim/shims/app/accessibility/
# check: covers=Keyboard:src/sim/shims/app/textinput/,src/sim/shims/app/keyboard/
# simrun's commands as an agent uses them (docs/reference.md).
exec python3 -m unittest discover -s $ROOT/tests/cli "$@"
