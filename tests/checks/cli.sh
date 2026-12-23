#!/bin/zsh -f
# check: timeout=400
# simrun's commands and `simrun mcp` as an agent uses them (docs/cli.md), in this checkout's sandbox.
exec python3 -m unittest discover -s $ROOT/tests/cli
