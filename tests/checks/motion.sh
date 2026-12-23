#!/bin/zsh -f
# check: own-server env=SIMRUND_MOTION=none
exec simrun run -p $PROFILE $TESTS/motiontest unavailable
