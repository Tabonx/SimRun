#!/bin/zsh -f
# check: needs=network
# check: covers=src/sim/shims/app/http/,src/sim/simns/
# TLS needs trustd, which simns starts on demand.
fail() { echo "FAIL $1"; exit 1; }
got=$(skyroom run -p $PROFILE $TESTS/nettest) && print -r -- $got
[[ $got == *'URLSession -> HTTP 200'* ]] || fail "URLSession over https"
got=$(skyroom run -p $PROFILE $TESTS/nwtest) && print -r -- $got
[[ $got == *'example.com:443 (TLS) -> ready'* ]] || fail "Network.framework over TLS"
