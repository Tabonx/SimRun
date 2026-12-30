#!/bin/zsh -f
# check: covers=tools/runtime-names
# check: own-server
exec tools/runtime-names "$SKYROOM_RUNTIME_ROOT"
