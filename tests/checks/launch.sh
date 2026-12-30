#!/bin/zsh -f
# check: own-server timeout=400 slow parts=classes
# check: covers=src/sim/shims/template/,src/host/skyroomd/session/template,src/host/skyroomd/session/spawn
# check: covers=src/host/skyroomd/server/launch.m,include/template_proto.h,include/approle.h
# check: covers=tests/cli/skyroom.py
# Launches from a template (docs/launch.md).
exec python3 -m unittest discover -s $ROOT/tests/launch "$@"
