#!/bin/zsh -f
# check: timeout=60
# check: covers=src/host/simrund/hub/,src/host/simrund/run/,src/host/simrund/apps/,src/host/simrund/inspector/log,src/host/simrund/interface/
# An app's page, offscreen: builds of two checkouts and of an older SimRun, and what is asked before data goes.
mkdir -p $TMP/data
SIMRUND_SOCKET=$TMP/s.sock SIMRUN_DATA=$TMP/data SIMRUND_LOG=$TMP/simrund.log $TESTS/hubtest app $APPS/SUI.app -RunSidebar "All Runs" || exit 1
echo ok
