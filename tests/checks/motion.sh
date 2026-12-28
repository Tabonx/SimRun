#!/bin/zsh -f
# check: own-server env=SIMRUND_MOTION=none slow
# check: covers=src/sim/shims/app/motion/,src/host/simrund/sim2host/motionhost,include/motion.h
exec simrun run -p $PROFILE $TESTS/motiontest unavailable
