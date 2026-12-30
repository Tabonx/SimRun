#!/bin/zsh -f
# check: covers=src/sim/shims/app/keychain/,include/keychain.h
exec skyroom run -p $PROFILE $TESTS/kctest
