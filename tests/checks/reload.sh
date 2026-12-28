#!/bin/zsh -f
# check: own-server parts=solo,views,duo,cached,sui,watch timeout=900
# `simrun reload` (docs/hot-reload.md).
exec $ROOT/tests/reload/test.py $PART
