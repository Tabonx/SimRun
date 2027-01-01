#!/bin/zsh -f
# check: own-server parts=solo,views,duo,cached,sui,watch,mac timeout=900 slow=solo,views,duo,cached,watch,mac any-runtime=mac macos=mac
# check: covers=solo:tests/reload/,src/host/skyroom/reload/,src/reload/ covers=views:tests/reload/,src/host/skyroom/reload/,src/reload/
# check: covers=duo:tests/reload/,src/host/skyroom/reload/,src/reload/ covers=cached:tests/reload/,src/host/skyroom/reload/,src/reload/
# check: covers=tests/reload/,src/host/skyroom/reload/,src/reload/ covers=watch:tests/reload/,src/host/skyroom/reload/ covers=mac:tests/reload/,src/host/skyroom/reload/,src/reload/,src/host/skyroomd/server/mac.m
# `skyroom reload` (docs/hot-reload.md).
exec $ROOT/tests/reload/test.py $PART
