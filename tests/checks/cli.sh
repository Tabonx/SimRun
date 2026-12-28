#!/bin/zsh -f
# check: own-server parts=7 timeout=400
# simrun's commands and `simrun mcp` as an agent uses them (docs/reference.md).
exec python3 -m unittest discover -s $ROOT/tests/cli "$@"
