#!/bin/zsh -f
# check: any-runtime
# check: covers=src/host/skyroomd/run/,src/host/skyroomd/interface/server,tests/run/
# What the Run sheet and Run App… offer and keep, without a window (tests/run/runtest.swift).
mkdir -p $TMP/data
lockf -k /tmp/skyroom-run-sheet.lock env SKYROOMD_SOCKET=$TMP/s.sock SKYROOM_DATA=$TMP/data $TESTS/runtest $APPS/SUI.app || exit 1
echo ok
