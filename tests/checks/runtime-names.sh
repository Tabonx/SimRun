#!/bin/zsh -f
# check: covers=tools/runtime-names
# check: own-server
exec tools/runtime-names "$SIMRUN_RUNTIME_ROOT"
