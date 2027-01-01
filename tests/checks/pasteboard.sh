#!/bin/zsh -f
# check: covers=src/sim/shims/app/pboard/,src/host/skyroomd/sim2host/pasteboardhost,include/pboard.h,tests/pboard/
$TESTS/hosttest || exit 1
exec skyroom run -p $PROFILE $TESTS/pbtest
