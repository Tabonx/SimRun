#!/bin/zsh -f
# check: slow any-runtime
# check: covers=src/host/skyroomd/session/spawn,src/sim/shims/template/loading
# check: covers=include/template_proto.h
# A process that takes long to start stops neither the Mac nor another SkyRoom (tests/launch/spawntest.c).
exec $TESTS/spawntest
