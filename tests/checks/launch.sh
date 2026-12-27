#!/bin/zsh -f
# check: own-server parts=2 timeout=400
# Launches from a template (docs/launch.md).
exec python3 -m unittest discover -s $ROOT/tests/launch "$@"
