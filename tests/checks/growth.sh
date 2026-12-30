#!/bin/zsh -f
# check: slow
# check: covers=src/sim/shims/app/render/,src/sim/simfb/
# An app takes no more memory regions with each pass of its run loop.
fail() { echo "FAIL $1"; exit 1; }
regions() {   # but those of 64 KB: Metal's pool of command buffers
  vmmap $pid 2>/dev/null | awk '/^(Untagged|VM_ALLOCATE)/ && !/\[ *64K/ {n++} END {print n + 0}'
}
work() {
  skyroom eval $pid "for (let i = 0; i < $1; i++) { await app.getByTestId('Increment').tap(); } await app.waitForIdle()" > /dev/null || fail "tap"
}
pid=$(skyroom run -p $PROFILE --detach --json $APPS/SUI.app | python3 -c 'import json, sys; print(json.load(sys.stdin)["pid"])')
work 3
before=$(regions)
work 20
after=$(regions)
echo "$before regions, $after after 20 taps"
(( before > 0 && after < before + 20 )) || fail "the app grows"
