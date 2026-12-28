#!/bin/zsh -f
# check: own-server parts=build,rebuild timeout=600 slow
# check: covers=tests/reload/,src/host/simrun/build/,src/host/simrun/reload/,src/host/simrund/apps/builds,src/host/simrund/apps/devicebuild
# `simrun build` against xcodebuild in the same build folder, and `simrun reload` when it needs a build (docs/build.md).
exec python3 $ROOT/tests/reload/test.py ${=PART:-build rebuild}
