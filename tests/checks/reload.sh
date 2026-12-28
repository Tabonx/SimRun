#!/bin/zsh -f
# check: own-server parts=solo,views,duo,cached,sui,watch timeout=900 slow=solo,views,duo,cached,watch
# check: covers=solo:tests/reload/,src/host/simrun/reload/,src/sim/shims/app/reload/ covers=views:tests/reload/,src/host/simrun/reload/,src/sim/shims/app/reload/
# check: covers=duo:tests/reload/,src/host/simrun/reload/,src/sim/shims/app/reload/ covers=cached:tests/reload/,src/host/simrun/reload/,src/sim/shims/app/reload/
# check: covers=tests/reload/,src/host/simrun/reload/,src/sim/shims/app/reload/ covers=watch:tests/reload/,src/host/simrun/reload/
# `simrun reload` (docs/hot-reload.md).
exec $ROOT/tests/reload/test.py $PART
