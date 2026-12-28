#!/bin/zsh -f
# check: covers=src/host/simrund/hub/page,src/host/simrund/hub/presentation,tests/hub/pagetest
# What the window with all runs shows for which runs, page and search, without the window (tests/hub/pagetest.swift).
$TESTS/pagetest || exit 1
echo ok
