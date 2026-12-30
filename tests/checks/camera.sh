#!/bin/zsh -f
# check: own-server env=SKYROOMD_PERMISSIONS=camera:denied,microphone:denied timeout=180 slow
# check: covers=src/sim/shims/camera/,src/sim/shims/app/camera/,src/sim/shims/app/audio/,src/host/skyroomd/sim2host/camerahost,include/camera.h
set -e
skyroom run -p $PROFILE $TESTS/cameratest gen-assets $TMP
ls $TMP
for what in gestalt devices config video photo qr picker; do
  skyroom run -p $PROFILE --camera $TMP/qr.png $TESTS/cameratest $what
done
skyroom run -p $PROFILE $TESTS/cameratest denied
