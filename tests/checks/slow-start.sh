#!/bin/zsh -f
# A process that takes long to start stops neither the Mac nor another SimRun (tests/launch/spawntest.c).
exec $TESTS/spawntest
