#!/bin/zsh -f
# check: covers=src/sim/shims/app/pboard/,src/host/simrund/sim2host/pasteboardhost,include/pboard.h
exec simrun run -p $PROFILE $TESTS/pbtest
