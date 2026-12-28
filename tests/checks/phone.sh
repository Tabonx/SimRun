#!/bin/zsh -f
# check: own-server parts=2 timeout=300
# The runs on a phone, with settings of the test's own (docs/remote.md).
[[ -x $TESTS/remotetest ]] || { echo "made without remote control"; exit 77; }
exec python3 -m unittest discover -s $ROOT/tests/remote "$@"
