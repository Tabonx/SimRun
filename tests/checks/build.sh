#!/bin/zsh -f
# check: own-server timeout=600
# `simrun build` against xcodebuild in the same build folder (docs/build.md).
exec python3 $ROOT/tests/reload/test.py build
