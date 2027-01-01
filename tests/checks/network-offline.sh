#!/bin/zsh -f
# check: needs=network
# check: covers=src/sim/shims/app/http/,src/sim/shims/app/webkit/
# An app that is offline sees no network, in URLSession, Network.framework, SCNetworkReachability and web views, and sees it
# again after. Connections to this Mac itself still work, as in airplane mode. What the app says it prints, without a flush.
python3 $ROOT/tests/net/server.py > $TMP/server &
trap "kill $!; skyroom quit NetTest -p $PROFILE" EXIT
fail() { echo "FAIL $1"; cat $TMP/server; skyroom logs NetTest -p $PROFILE; exit 1; }
wait_for() {   # a line of the app's log after those `forget` has left behind
  for i in {1..200}; do
    tail -n +$seen $log | grep -qxF -- "$1" && return
    sleep 0.1
  done
  fail "no \"$1\""
}
forget() { seen=$(($(wc -l < $log) + 1)); }
eval_() { skyroom eval NetTest -p $PROFILE "$1" || fail "$1"; }
mapped() { [[ $(eval_ "console.log(objc.send('Net', 'connectMapped:port:', '$1', $port))") == $2 ]] || fail "::ffff:$1 isn't $2"; }
launch() {
  log=$(skyroom run --detach --json -p $PROFILE "$@" $APPS/NetTest.app | python3 -c 'import json, sys; print(json.load(sys.stdin)["log"])')
  seen=1
}
until [[ -s $TMP/server ]]; do sleep 0.1; done
url=$(head -1 $TMP/server)
port=${url##*:}
host=${${url#http://}%:*}

online="path: satisfied, some interfaces, v4 false, dns false"
offline="path: unsatisfied notAvailable, no interfaces, v4 false, dns false"
launch
wait_for $online
eval_ "objc.send('Net', 'connect:port:', '$host', $port); objc.send('Net', 'show:', '$url/page'); objc.send('Net', 'loadCached:', '$url/cached')"
wait_for "connection: ready"
wait_for "loaded 200, 35 bytes"
wait_for "page loaded"
eval_ "objc.send('Net', 'load:', '$url/slow')"
mapped $host 0
for i in {1..200}; do grep -q /slow $TMP/server && break; sleep 0.1; done

forget
eval_ "app.network.setOffline(true)"
wait_for $offline
wait_for "reachable: false"
wait_for "failed NSURLErrorDomain -1009"   # the slow one, on its way
grep -q "connection: failed" $log || fail "the open connection goes on"
forget
eval_ "objc.send('Net', 'load:', '$url/refused')"
wait_for "failed NSURLErrorDomain -1009"
eval_ "objc.send('Net', 'show:', '$url/refused')"
wait_for "page failed NSURLErrorDomain -1009"
eval_ "objc.send('Net', 'loadCached:', '$url/cached')"
wait_for "loaded 200, 35 bytes"
forget
eval_ "objc.send('Net', 'load:', 'http://127.0.0.1:$port/refused')"   # a server on this Mac stands in for one far away
wait_for "failed NSURLErrorDomain -1009"
eval_ "objc.send('Net', 'connect:port:', '127.0.0.1', $port)"
wait_for "connection: ready"
mapped 127.0.0.1 0
mapped $host 51   # ENETUNREACH
eval_ "objc.send('Net', 'loadPatiently:', '$url/patient')"
wait_for "waits for connectivity"
grep -E "refused|patient" $TMP/server && fail "a request got out"

forget
eval_ "app.network.setOffline(false)"
wait_for $online
wait_for "reachable: true"
wait_for "loaded 200, 35 bytes"   # the patient one
grep -q /patient $TMP/server || fail "the request that waited didn't go out"
eval_ "objc.send('Net', 'show:', '$url/again')"
wait_for "page loaded"

skyroom quit NetTest -p $PROFILE
launch --network offline
wait_for $offline
eval_ "objc.send('Net', 'show:', '$url/refused')"
wait_for "page failed NSURLErrorDomain -1009"
eval_ "app.network.setOffline(false)"
wait_for $online
forget
eval_ "objc.send('Net', 'show:', '$url/last')"
wait_for "page loaded"
! grep refused $TMP/server
