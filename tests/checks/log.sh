#!/bin/zsh -f
# check: covers=src/host/simrund/server/detached.m,src/sim/shims/app/system/oslog.m
# What an app prints is in its log at once, though the log is a file and the app never flushes.
simrun run -p $PROFILE $TESTS/oslogtest || exit 1
simrun run --detach -p $PROFILE $APPS/NetTest.app || exit 1
trap "simrun quit NetTest -p $PROFILE" EXIT
simrun eval NetTest -p $PROFILE "objc.send('Net', 'write:', 3)"
simrun logs NetTest -p $PROFILE | grep -qx "line 2 of a log that has some words in it"
