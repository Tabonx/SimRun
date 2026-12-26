#!/bin/zsh -f
# A run's window without showing it (tests/window/windowtest.m): looking and control, the frame, what tells runs apart, what
# Copy for Agent leaves out, which SimRun its menus open, and its inspector: every tab, and the questions before data goes.
$TESTS/windowtest || exit 1
echo ok
