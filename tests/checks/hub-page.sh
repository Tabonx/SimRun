#!/bin/zsh -f
# check: covers=src/host/simrund/hub/,tests/hub/
# The window with all runs, offscreen: what it shows for which runs, page and search (tests/hub/pagetest.swift), and its
# keys, menus and selection (tests/hub/hubtest.swift).
mkdir -p $TMP/data
SIMRUND_SOCKET=$TMP/s.sock SIMRUN_DATA=$TMP/data SIMRUND_LOG=$TMP/simrund.log $TESTS/pagetest -RunSidebar "All Runs" -RunFolders "()" || exit 1
echo ok
