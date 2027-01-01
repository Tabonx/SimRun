#!/bin/zsh -f
# check: own-server timeout=400 parts=classes any-runtime=Requests,Skill,Diff,Sheet
# check: covers=Diff:src/host/png/,src/host/skyroom/diff
# check: covers=Screenshot:src/script/js/locator.js,src/host/png/,src/host/skyroomd/session/screenshot,src/host/skyroomd/server/screen.m
# check: covers=Skill:src/host/skyroom/skill.m,skills/
# check: covers=Launching:src/host/skyroom/client,src/host/skyroomd/apps/appinfo,src/host/skyroom/launch.m,src/host/skyroomd/session/,src/host/skyroomd/device/,include/protocol.h,include/skyroomd_proto.h,include/approle.h
# check: covers=Launching:src/host/skyroomd/server/server.h,src/host/skyroomd/server/clients.m,src/host/skyroomd/server/detached.m,src/host/skyroomd/server/launch.m,src/host/skyroomd/server/launches.m,src/host/skyroomd/server/requests.m,src/host/skyroomd/server/run.m,src/host/skyroomd/server/runs.m
# check: covers=Exits:src/host/skyroom/client,src/host/skyroom/command,src/host/skyroom/crash.m,src/host/skyroomd/crash/,include/skyroomd_proto.h
# check: covers=Exits:src/host/skyroomd/server/clients.m,src/host/skyroomd/server/detached.m,src/host/skyroomd/server/record.m,src/host/skyroomd/server/run.m
# check: covers=Names:src/host/skyroom/client,src/host/skyroom/command,src/host/skyroom/skyroom.m,src/host/skyroomd/apps/,src/host/skyroomd/server/lookup.m
# check: covers=WhichRun:src/host/skyroom/apps.m,src/host/skyroomd/server/detached.m,src/host/skyroomd/server/lookup.m,src/host/skyroomd/server/record.m,src/host/skyroomd/server/runs.m
# check: covers=Interface:src/host/skyroom/skyroom.m,src/host/skyroom/set.m,src/host/skyroom/state.m,src/host/skyroomd/server/,src/host/skyroomd/run/,src/host/skyroomd/interface/,src/host/running/,include/skyroomd_proto.h
# check: covers=Server:src/host/skyroom/client,src/host/skyroom/devices.m,include/skyroomd_proto.h,src/host/skyroomd/server/main.m,src/host/skyroomd/server/skyroomd.m,src/host/skyroomd/server/clients.m,src/host/skyroomd/server/devices.m
# check: covers=Requests:src/host/skyroomd/server/requests,src/host/skyroomd/server/skyroomd.m,src/host/skyroomd/server/clients.m,tests/check.py
# check: covers=Scripts:src/host/skyroom/eval.m,src/host/skyroom/inspect.m,src/host/skyroomd/session/scriptrun,src/host/skyroomd/session/session,src/host/skyroomd/session/recorder,src/script/,src/sim/shims/app/script/
# check: covers=Scripts:include/protocol.h,src/host/skyroomd/server/conditions.m,src/host/skyroomd/server/detached.m,src/host/skyroomd/server/screen.m
# check: covers=TwoScripts:src/script/context.m,src/script/script.m,src/sim/shims/app/script/ui.m,src/sim/shims/app/settings/language.m
# check: covers=FirstScript:src/script/script.m,src/sim/shims/app/script/platform.m,src/sim/shims/app/script/ax,src/sim/shims/app/accessibility/
# check: covers=Keyboard:src/sim/shims/app/textinput/,src/sim/shims/app/keyboard/
# skyroom's commands as an agent uses them (docs/reference.md).
exec python3 -m unittest discover -s $ROOT/tests/cli "$@"
