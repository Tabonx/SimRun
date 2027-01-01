#!/bin/zsh -f
# check: own-server timeout=600 slow=State parts=classes any-runtime=Options
# check: covers=src/sim/shims/determinism/,src/host/skyroom/determinism.m
# check: covers=src/sim/common/clock.h
# check: covers=Network:src/sim/shims/app/http/,src/sim/shims/app/script/network.m,src/script/js/network.js
# check: covers=Clock:src/script/clock.m,src/script/js/clock.js,src/sim/shims/app/render/pace,src/sim/simfb/,src/host/skyroomd/session/recorder
# check: covers=State:src/host/skyroomd/apps/appdata,src/host/skyroomd/server/data.m,src/host/skyroomd/server/state.m,src/host/skyroomd/server/profiles.m,src/host/skyroom/state.m
# check: covers=tests/cli/skyroom.py
# The same run twice (docs/determinism.md).
exec python3 -m unittest discover -s $ROOT/tests/determinism "$@"
