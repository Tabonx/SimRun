#!/bin/zsh -f
# check: own-server
# check: covers=src/sim/simns/,src/sim/shims/locationd/,src/sim/shims/containermanagerd/,src/sim/shims/storekitd/,src/sim/shims/webinspectord/
# check: covers=include/simns_proto.h,src/host/skyroomd/server/simns.m
# check: covers=src/sim/shims/lsd/,src/sim/shims/cfprefsd/,src/sim/shims/xpcservices/
# The runtime's daemons come back after they have died, and what apps have of them stays good (docs/simns.md).
skyroom run $TESTS/relaunch || { grep storekitd $SKYROOMD_LOG | tail -40; exit 1; }
