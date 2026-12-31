#!/bin/zsh -f
# check: timeout=60 any-runtime
# check: covers=src/host/skyroomd/hub/,src/host/skyroomd/run/,src/host/skyroomd/apps/,src/host/skyroomd/inspector/log,src/host/skyroomd/interface/
# An app's page, offscreen: builds of two checkouts and of an older SkyRoom, and what is asked before data goes.
mkdir -p $TMP/data
SKYROOMD_SOCKET=$TMP/s.sock SKYROOM_DATA=$TMP/data SKYROOMD_LOG=$TMP/skyroomd.log $TESTS/hubtest app $APPS/SUI.app -RunSidebar "All Runs" -RunFolders "(\"$TMP/data/older/runs\")" || exit 1
echo ok
