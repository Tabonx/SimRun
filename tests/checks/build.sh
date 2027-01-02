#!/bin/zsh -f
# check: own-server parts=build,scripts,trust,rebuild timeout=600 slow any-runtime=build
# check: covers=tests/reload/,src/host/skyroom/build/,src/host/skyroom/reload/,src/host/skyroomd/apps/builds,src/host/skyroomd/apps/devicebuild
# `skyroom build` against xcodebuild in the same build folder, and `skyroom reload` when it needs a build (docs/build.md).
exec python3 $ROOT/tests/reload/test.py ${=PART:-build scripts trust rebuild}
