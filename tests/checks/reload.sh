#!/bin/zsh -f
# check: own-server timeout=900
# `simrun reload` (docs/hot-reload.md).
exec $ROOT/tests/reload/test.py
