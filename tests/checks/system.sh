#!/bin/zsh -f
# check: own-server parts=10 timeout=900 needs=network
# What the system does for an app: links, notifications, tasks, widgets, purchases, places (docs/system.md).
exec python3 -m unittest discover -s $ROOT/tests/system "$@"
