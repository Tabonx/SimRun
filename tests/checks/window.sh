#!/bin/zsh -f
# A run's window without showing it (tests/window/windowtest.m): looking and control, the frame, what tells runs apart, and what
# Copy for Agent leaves out, and which SimRun its menus open.
$TESTS/windowtest || exit 1
echo ok
