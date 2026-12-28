#!/bin/zsh -f
# check: slow
# check: covers=src/host/simrund/session/spawn,src/sim/shims/template/loading
# check: covers=include/template_proto.h
# A process that takes long to start stops neither the Mac nor another SimRun (tests/launch/spawntest.c).
exec $TESTS/spawntest
