#!/bin/zsh -f
# What an app prints is in its log at once, though the log is a file and the app never flushes.
simrun run --detach -p $PROFILE $APPS/NetTest.app || exit 1
trap "simrun quit NetTest -p $PROFILE" EXIT
simrun eval NetTest -p $PROFILE "objc.send('Net', 'write:', 3)"
simrun logs NetTest -p $PROFILE | grep -qx "line 2 of a log that has some words in it"
