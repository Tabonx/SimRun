#!/bin/zsh -f
# check: own-server timeout=400 slow parts=classes
# check: covers=src/sim/shims/template/,src/host/simrund/session/template,src/host/simrund/session/spawn
# check: covers=src/host/simrund/server/launch.m,include/template_proto.h,include/approle.h
# check: covers=tests/cli/simrun.py
# Launches from a template (docs/launch.md).
exec python3 -m unittest discover -s $ROOT/tests/launch "$@"
