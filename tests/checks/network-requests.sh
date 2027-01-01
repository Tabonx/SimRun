#!/bin/zsh -f
# check: covers=src/log/,src/sim/shims/app/http/,src/sim/shims/app/script/network.m,src/script/js/network.js
# app.network.requests() lists the requests of an app that was launched as usual, before any script ran.
python3 $ROOT/tests/net/server.py > $TMP/server &
trap "kill $!; skyroom quit NetTest -p $PROFILE" EXIT
fail() { echo "FAIL $1"; exit 1; }
until [[ -s $TMP/server ]]; do sleep 0.1; done
url=http://127.0.0.1:${$(head -1 $TMP/server)##*:}
skyroom run --detach -p $PROFILE $APPS/NetTest.app || fail "launch"
skyroom eval NetTest -p $PROFILE <<JS || fail "requests"
const load = (url, how = "load:") => objc.send("Net", how, url);
const ended = async (pattern, n) => {
  const requests = () => app.network.requests(pattern).filter(r => r.from);
  for (let i = 0; i < 200 && requests().length < n; i++) {
    await sleep(50);
  }
  return requests().map(r => [r.method, r.url.replace("$url", ""), r.status ?? r.error, r.from].join(" ")).join();
};
load("$url/slow");
load("$url/a?b=c");
expect(await ended("**/a?b=c", 1)).toBe("GET /a?b=c 200 network");
expect(app.network.requests("**/a?b=c")[0].ms).toBeLessThan(20000);
load("$url/redirect");
expect(await ended("**/{redirect,end}", 2)).toBe("GET /redirect 302 network,GET /end 200 network");
load("$url/cached", "loadCached:");
await ended("**/cached", 1);
load("$url/cached", "loadCached:");
expect(await ended("**/cached", 2)).toBe("GET /cached 200 network,GET /cached 200 cache");
load("http://127.0.0.1:1/");
expect(await ended("http://127.0.0.1:1/", 1)).toBe("GET http://127.0.0.1:1/ -1004 network");
expect(Object.keys(app.network.requests("**/slow")[0]).sort().join()).toBe("method,url");   // still on its way
app.route("**/routed", { json: {} });
load("$url/routed");
expect(await ended("**/routed", 1)).toBe("GET /routed 200 route");
expect(app.network.requests("**/routed").length).toBe(1);
load("$url/redirect", "loadUnredirected:");
expect(await ended("**/redirect", 2)).toBe("GET /redirect 302 network,GET /redirect 302 network");
JS
seen='app.network.requests(); app.network.requests("**/none")'
skyroom eval NetTest -p $PROFILE "$seen" 2> $TMP/seen || fail "requests without a socket"
grep "own sockets" $TMP/seen && fail "URLSession as a socket of the app"
for call in connect 'connect$NOCANCEL' connectx; do
  port=$(skyroom eval NetTest -p $PROFILE "$seen; const port = objc.send('Net', 'connectBy:', '$call'); console.log(port); $seen" 2> $TMP/seen) || fail "$call"
  (( $(grep -c "own sockets, which it can't see, were opened to .*127.0.0.1:$port$" $TMP/seen) == 1 )) || fail "$call to $port: $(<$TMP/seen)"
done
until skyroom logs NetTest -p $PROFILE | grep -qE "^(loaded 302|failed NSCocoa)"; do sleep 0.1; done
skyroom logs NetTest -p $PROFILE | grep -q "^loaded 302" || fail "a redirect that the app declines"

skyroom eval NetTest -p $PROFILE --timeout 1 <<JS
app.route("**/held", () => {});
objc.send("Net", "load:", "$url/held");
await new Promise(() => {});
JS
(( $? == 5 )) || fail "exit status of a script that takes too long"
skyroom eval NetTest -p $PROFILE <<JS || fail "requests after a script that was cancelled"
const ended = async pattern => {
  for (let i = 0; i < 200 && !app.network.requests(pattern).at(-1)?.from; i++) {
    await sleep(50);
  }
  return app.network.requests(pattern).at(-1).from;
};
expect(await ended("**/held")).toBe("network");
objc.send("Net", "load:", "$url/after");
expect(await ended("**/after")).toBe("network");
expect(app.network.requests("**/routed").length).toBe(1);
objc.send("Net", "load:", "$url/routed");
for (let i = 0; i < 100 && app.network.requests("**/routed").length < 2; i++) {
  await sleep(50);
}
expect(await ended("**/routed")).toBe("route");
JS

# A request is answered by the script whose route it is, whatever other scripts do meanwhile.
skyroom eval NetTest -p $PROFILE <<JS || fail "a route that answers later"
app.unroute();
app.route("**/later", async route => {
  await sleep(1500);
  await route.fulfill({ response: await route.fetch(), status: 299 });
});
JS
skyroom eval NetTest -p $PROFILE --timeout 1 <<JS
app.route("**/dropped", async route => {
  app.unroute("**/dropped");
  await route.fetch({ url: "$url/slow" });
});
objc.send("Net", "load:", "$url/later");
objc.send("Net", "load:", "$url/dropped");
await new Promise(() => {});
JS
skyroom eval NetTest -p $PROFILE <<JS || fail "requests of two scripts, one cancelled"
const answer = async pattern => {
  for (let i = 0; i < 200 && !app.network.requests(pattern).at(-1)?.from; i++) {
    await sleep(50);
  }
  const { status, error, from } = app.network.requests(pattern).at(-1);
  return [status ?? error, from].join(" ");
};
expect(await answer("**/later")).toBe("299 route");
expect(await answer("**/dropped")).toBe("200 network");
let refused = "";
try {
  app.route("**/x");
} catch (e) {
  refused = e.message;
}
expect(refused).toMatch(/^route needs/);
JS

# skyroom eval tells what failed since the last script, once
told() {   # <script>
  skyroom eval NetTest -p $PROFILE "const load = (url, how = 'load:') => objc.send('Net', how, '$url' + url); $1" 2>&1 > /dev/null
}
told 1 > /dev/null
load="load('/broken'); load('/broken'); await app.waitForIdle()"
[[ $(told $load) == "warning: a request of the app failed with status 500: GET $url/broken (2 times)" ]] || fail "a request that failed: $(told $load)"
quiet=$(told "load('/fine'); objc.send('Net', 'load:', 'http://me:secret@${url#http://}/auth'); await app.waitForIdle(); app.route('**/broken', { status: 500 }); $load; app.unroute(); app.network.setOffline(true); load('/off'); await sleep(300); app.network.setOffline(false)")
[[ -z $quiet ]] || fail "what the script did itself: $quiet"
complaints=$(told "objc.send('Net', 'complain:', 5)")
[[ $(grep -c '^warning: the app logged an error: \[com.example.net:test\] number [0-2] 🧨*…$' <<< $complaints) == 3 && $complaints == *"and 2 more errors, see \`skyroom logs\`" ]] ||
  fail "what the app logged: $complaints"
