#!/bin/zsh -f
# check: covers=src/keychain/,src/sim/shims/app/keychain/,include/keychain.h
exec skyroom run -p $PROFILE $TESTS/kctest
