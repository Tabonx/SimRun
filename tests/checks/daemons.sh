#!/bin/zsh -f
# check: own-server
# The runtime's daemons come back after they have died, and what apps have of them stays good (docs/simns.md).
simrun run $TESTS/relaunch || { grep storekitd $SIMRUND_LOG | tail -40; exit 1; }
