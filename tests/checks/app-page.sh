#!/bin/zsh -f
# check: timeout=60
# An app's page and its Run sheet, offscreen: builds of two checkouts and of an older SimRun, options, a profile in use.
mkdir -p $TMP/data
SIMRUND_SOCKET=$TMP/s.sock SIMRUN_DATA=$TMP/data SIMRUND_LOG=$TMP/simrund.log $TESTS/hubtest app $APPS/SUI.app -RunSidebar "All Runs" || exit 1
echo ok
