#!/bin/zsh -f
# check: own-server env=SKYROOMD_MOTION=none slow
# check: covers=src/sim/shims/app/motion/,src/host/skyroomd/sim2host/motionhost,include/motion.h
exec skyroom run -p $PROFILE $TESTS/motiontest unavailable
