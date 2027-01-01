#!/bin/zsh -f
# check: covers=src/sim/shims/app/app.m,src/sim/shims/app/system/health.m,tests/health/
# A framework that the program loads late is changed before its first use (SRWhenUsed in src/sim/shims/app/app.h).
exec skyroom run --headless -p $PROFILE $TESTS/latehealth
