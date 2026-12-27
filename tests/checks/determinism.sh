#!/bin/zsh -f
# check: own-server timeout=600
# The same run twice (docs/determinism.md).
exec python3 -m unittest discover -s $ROOT/tests/determinism "$@"
