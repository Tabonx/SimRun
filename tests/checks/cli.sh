#!/bin/zsh -f
# check: own-server timeout=400 parts=classes
# check: covers=Diff:src/host/png/,src/host/simrun/diff
# check: covers=Screenshot:src/host/png/,src/host/simrund/session/screenshot,src/host/simrund/server/screen.m
# check: covers=Skill:src/host/simrun/skill.m,skills/
# check: covers=Launching:src/host/simrun/client,src/host/simrun/launch.m,src/host/simrund/session/,src/host/simrund/device/,include/protocol.h,include/simrund_proto.h,include/approle.h
# check: covers=Launching:src/host/simrund/server/server.h,src/host/simrund/server/clients.m,src/host/simrund/server/detached.m,src/host/simrund/server/launch.m,src/host/simrund/server/launches.m,src/host/simrund/server/requests.m,src/host/simrund/server/run.m,src/host/simrund/server/runs.m
# check: covers=Exits:src/host/simrun/client,src/host/simrun/command,src/host/simrun/crash.m,src/host/simrund/crash/,include/simrund_proto.h
# check: covers=Exits:src/host/simrund/server/clients.m,src/host/simrund/server/detached.m,src/host/simrund/server/record.m,src/host/simrund/server/run.m
# check: covers=Names:src/host/simrun/client,src/host/simrun/command,src/host/simrun/simrun.m,src/host/simrund/apps/,src/host/simrund/server/lookup.m
# check: covers=WhichRun:src/host/simrun/apps.m,src/host/simrund/server/detached.m,src/host/simrund/server/lookup.m,src/host/simrund/server/record.m,src/host/simrund/server/runs.m
# check: covers=Interface:src/host/simrun/simrun.m,src/host/simrun/set.m,src/host/simrun/state.m,src/host/simrund/server/,src/host/simrund/run/,src/host/simrund/interface/,src/host/running/,include/simrund_proto.h
# check: covers=Server:src/host/simrun/client,src/host/simrun/devices.m,include/simrund_proto.h,src/host/simrund/server/main.m,src/host/simrund/server/simrund.m,src/host/simrund/server/clients.m,src/host/simrund/server/devices.m
# check: covers=Requests:src/host/simrund/server/requests,src/host/simrund/server/simrund.m,src/host/simrund/server/clients.m,tests/check.py
# check: covers=Scripts:src/host/simrun/eval.m,src/host/simrun/inspect.m,src/host/simrund/session/scriptrun,src/host/simrund/session/session,src/host/simrund/session/recorder,src/sim/shims/app/script/
# check: covers=Scripts:include/protocol.h,src/host/simrund/server/conditions.m,src/host/simrund/server/detached.m,src/host/simrund/server/screen.m
# check: covers=FirstScript:src/sim/shims/app/script/script.m,src/sim/shims/app/script/ax,src/sim/shims/app/accessibility/
# check: covers=Keyboard:src/sim/shims/app/textinput/,src/sim/shims/app/keyboard/
# simrun's commands as an agent uses them (docs/reference.md).
exec python3 -m unittest discover -s $ROOT/tests/cli "$@"
