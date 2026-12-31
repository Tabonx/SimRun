#!/bin/zsh -f
# check: any-runtime
# check: covers=src/host/skyroomd/hub/page,src/host/skyroomd/hub/presentation,tests/hub/pagetest
# What the window with all runs shows for which runs, page and search, without the window (tests/hub/pagetest.swift).
$TESTS/pagetest || exit 1
echo ok
