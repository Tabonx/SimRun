#!/bin/zsh -f
# check: timeout=180 parts=classes any-runtime macos
# check: covers=src/mac/picture.m,src/mac/ui.m,src/mac/ticks.m,src/mac/hide.m,src/mac/platform.m,include/protocol.h
# check: covers=src/host/skyroomd/session/screenshot,src/host/skyroomd/session/recorder,src/host/skyroomd/server/screen.m,src/host/skyroomd/server/detached.m,tests/mac/,tests/apps/mactest/
# check: covers=src/mac/inspect.m,src/script/inspect.m,src/host/skyroom/inspect.m,src/host/skyroomd/inspector/layer,src/host/skyroomd/inspector/contrast,src/host/skyroomd/session/layerstream
# check: covers=ScriptsTest:src/script/context.m,src/script/script.m,src/script/web.m,src/mac/input.m,src/mac/platform.m,src/script/js/run.js
# check: covers=StuckScriptTest:src/script/context.m,src/mac/platform.m
# A picture of a macOS app is what the window server draws, where a script says the elements are, or an error says why there is none.
# `skyroom inspect` says of its layers what the picture shows.
# ScriptsTest, StuckScriptTest: two scripts at once.
exec python3 -m unittest discover -s $ROOT/tests/mac "$@"
