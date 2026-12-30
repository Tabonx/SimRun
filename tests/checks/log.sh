#!/bin/zsh -f
# check: covers=src/host/skyroomd/server/detached.m,src/sim/shims/app/system/oslog.m
# What an app prints is in its log at once, though the log is a file and the app never flushes.
skyroom run -p $PROFILE $TESTS/oslogtest || exit 1
skyroom run --detach -p $PROFILE $APPS/NetTest.app || exit 1
trap "skyroom quit NetTest -p $PROFILE" EXIT
skyroom eval NetTest -p $PROFILE "objc.send('Net', 'write:', 3)"
skyroom logs NetTest -p $PROFILE | grep -qx "line 2 of a log that has some words in it"
