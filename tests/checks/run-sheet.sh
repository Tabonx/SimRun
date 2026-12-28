#!/bin/zsh -f
# check: covers=src/host/simrund/run/,src/host/simrund/interface/server,tests/run/
# What the Run sheet offers and keeps, without its window (tests/run/runtest.swift).
mkdir -p $TMP/data
SIMRUND_SOCKET=$TMP/s.sock SIMRUN_DATA=$TMP/data $TESTS/runtest $APPS/SUI.app || exit 1
echo ok
