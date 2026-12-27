#!/bin/zsh -f
# check: own-server parts=3 timeout=600
# The same run twice (docs/determinism.md).
exec python3 -m unittest discover -s $ROOT/tests/determinism "$@"
