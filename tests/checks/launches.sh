#!/bin/zsh -f
# check: covers=src/host/simrund/server/
# Where a run stands and who has which profile, without an app (tests/launches/launchestest.m).
$TESTS/launchestest || exit 1
echo ok
