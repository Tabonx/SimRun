#!/bin/zsh -f
# check: covers=src/sim/shims/app/swift/,tests/swift/
# The index of Swift conformances (docs/launch.md) answers as the runtime's own search does: the runtime compares the two
# itself when told to, and aborts at a difference. And it is used: what the search takes tens of times longer for.
run() {
  skyroom run -p $PROFILE $TESTS/conformances $TESTS/libLate.dylib 2>$TMP/errors || { cat $TMP/errors; exit 1; }
}
cpu() {
  awk '/^CPU/ {print $2}' $TMP/errors
}
indexed=$(run) || { print -r -- $indexed; exit 1; }
fast=$(cpu)
searched=$(CONFORMANCES_DISABLE=1 run) || { print -r -- $searched; exit 1; }
slow=$(cpu)
validated=$(SWIFT_DEBUG_VALIDATE_SHARED_CACHE_PROTOCOL_CONFORMANCES=1 run) || { print -r -- $validated; exit 1; }
print -r -- $indexed
echo "CPU for 1000 types: $fast ms, $slow ms without the index"
[[ $indexed == $searched ]] || { echo "FAIL without the index it says:"; print -r -- $searched; exit 1; }
[[ $indexed == $validated ]] || { echo "FAIL validated it says:"; print -r -- $validated; exit 1; }
# Swift asks for an index only if the libraries come from a shared cache
(( slow > 5 * fast )) || { echo "FAIL the runtime still searches, or found no shared cache (docs/launch.md)"; exit 1; }
