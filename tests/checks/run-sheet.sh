#!/bin/zsh -f
# check: covers=src/host/simrund/run/,src/host/simrund/interface/server,tests/run/
# What the Run sheet and Run App… offer and keep, without a window (tests/run/runtest.swift).
mkdir -p $TMP/data
lockf -k /tmp/simrun-run-sheet.lock env SIMRUND_SOCKET=$TMP/s.sock SIMRUN_DATA=$TMP/data $TESTS/runtest $APPS/SUI.app || exit 1
echo ok
