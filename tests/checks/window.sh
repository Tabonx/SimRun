#!/bin/zsh -f
# check: any-runtime
# check: covers=src/host/skyroomd/run/,src/host/skyroomd/inspector/,src/host/skyroomd/server/runwindow.m,src/host/skyroomd/server/menus.m
# check: covers=src/host/skyroomd/window.h,src/host/skyroomd/session/session,src/host/skyroomd/session/private.h,src/host/skyroomd/server/data.m,src/host/skyroomd/server/inspector.m
# check: covers=src/host/skyroomd/session/mirrorwindow,src/host/skyroomd/session/inputview,src/host/skyroomd/session/stateview,src/host/skyroomd/session/recorder,src/host/skyroomd/session/markview,src/host/skyroomd/server/mark.m
# A run's window without showing it (tests/window/windowtest.m): looking and control, the frame, what tells runs apart, what
# Copy for Agent leaves out, which SkyRoom its menus open, and its inspector: every tab, the questions before data goes, and a place marked for an agent.
$TESTS/windowtest || exit 1
echo ok
