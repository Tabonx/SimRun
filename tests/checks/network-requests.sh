#!/bin/zsh -f
# app.network.requests() lists the requests of an app that was launched as usual, before any script ran.
python3 $ROOT/tests/net/server.py > $TMP/server &
trap "kill $!; simrun quit NetTest -p $PROFILE" EXIT
fail() { echo "FAIL $1"; exit 1; }
until [[ -s $TMP/server ]]; do sleep 0.1; done
url=http://127.0.0.1:${$(head -1 $TMP/server)##*:}
simrun run --detach -p $PROFILE $APPS/NetTest.app || fail "launch"
simrun eval NetTest -p $PROFILE <<JS || fail "requests"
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
JS
