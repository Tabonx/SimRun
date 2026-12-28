#!/bin/zsh -f
# check: own-server parts=build,rebuild timeout=600
# `simrun build` against xcodebuild in the same build folder, and `simrun reload` when it needs a build (docs/build.md).
exec python3 $ROOT/tests/reload/test.py ${=PART:-build rebuild}
