#!/bin/zsh -f
# check: covers=src/sim/shims/app/keychain/,include/keychain.h
exec simrun run -p $PROFILE $TESTS/kctest
