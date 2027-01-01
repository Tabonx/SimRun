#!/bin/zsh -f
# check: covers=src/sim/shims/app/tcc/,src/sim/shims/tccd/,tests/permissions/
# An app of the system has the permissions that its entitlements say.
exec skyroom run --headless -p $PROFILE $TESTS/entitled
