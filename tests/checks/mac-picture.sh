#!/bin/zsh -f
# check: timeout=180 any-runtime
# check: covers=src/mac/picture.m,src/mac/ui.m,src/mac/ticks.m,src/mac/hide.m,src/mac/platform.m,include/protocol.h
# check: covers=src/host/skyroomd/session/screenshot,src/host/skyroomd/server/screen.m,src/host/skyroomd/server/detached.m,tests/mac/,tests/apps/mactest/
# A picture of a macOS app is what the window server draws, where a script says the elements are, or an error says why there is none.
exec python3 -m unittest discover -s $ROOT/tests/mac "$@"
