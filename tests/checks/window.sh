#!/bin/zsh -f
# check: covers=src/host/simrund/run/,src/host/simrund/inspector/,src/host/simrund/server/runwindow.m,src/host/simrund/server/menus.m
# check: covers=src/host/simrund/window.h,src/host/simrund/session/session,src/host/simrund/session/private.h,src/host/simrund/server/data.m,src/host/simrund/server/inspector.m
# check: covers=src/host/simrund/session/mirrorwindow,src/host/simrund/session/inputview,src/host/simrund/session/stateview,src/host/simrund/session/recorder
# A run's window without showing it (tests/window/windowtest.m): looking and control, the frame, what tells runs apart, what
# Copy for Agent leaves out, which SimRun its menus open, and its inspector: every tab, and the questions before data goes.
$TESTS/windowtest || exit 1
echo ok
