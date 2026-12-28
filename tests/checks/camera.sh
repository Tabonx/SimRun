#!/bin/zsh -f
# check: own-server env=SIMRUND_PERMISSIONS=camera:denied,microphone:denied timeout=180 slow
# check: covers=src/sim/shims/camera/,src/sim/shims/app/camera/,src/sim/shims/app/audio/,src/host/simrund/sim2host/camerahost,include/camera.h
set -e
simrun run -p $PROFILE $TESTS/cameratest gen-assets $TMP
ls $TMP
for what in gestalt devices config video photo qr picker; do
  simrun run -p $PROFILE --camera $TMP/qr.png $TESTS/cameratest $what
done
simrun run -p $PROFILE $TESTS/cameratest denied
