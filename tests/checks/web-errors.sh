#!/bin/zsh -f
# check: covers=src/log/,src/sim/shims/app/webkit/
# What goes wrong on a web page is in the app's log with its file and line, and a script is told of it. What the page logs otherwise isn't.
mkdir $TMP/page
cat > $TMP/page/index.html <<'HTML'
<h1>Errors</h1><script src=app.js></script><iframe srcdoc="<script>console.error('in a frame')</script>"></iframe>
HTML
cat > $TMP/page/app.js <<'JS'
console.log('a word');
console.error('no', 'such', { day: 5 }, new TypeError('inner'));
function last() { console.error('from a function'); }
last();
setTimeout(() => {
  missing();
});
Promise.reject(new Error('refused'));
Promise.reject('without an error');
const circle = {};
circle.self = circle;
console.error(circle, 1n, null);
// what can't be told, or not whole, doesn't trouble the page
console.error(new Uint8Array(3e7), { inner: new Float32Array(2) });
console.error('x'.repeat(3999) + '😀');
const { proxy, revoke } = Proxy.revocable({}, {});
revoke();
console.error(proxy);
Promise.reject(proxy);
window.onerror = message => { document.title += message; };
document.body.append(Object.assign(document.createElement('p'), { textContent: typeof webkit }));
JS
python3 -u -m http.server --bind 127.0.0.1 --directory $TMP/page 0 > $TMP/server 2>&1 &
trap "kill $!; skyroom quit WebTest -p $PROFILE" EXIT
fail() { echo "FAIL $1"; skyroom logs WebTest -p $PROFILE; exit 1; }
until [[ -s $TMP/server ]]; do sleep 0.1; done
url=http://127.0.0.1:${${"$(<$TMP/server)"#*port }%% *}
skyroom run --detach -p $PROFILE $APPS/WebTest.app $url/ || fail "launch"
skyroom eval WebTest -p $PROFILE "await expect(app.getByText('undefined')).toBeVisible(); await app.waitForIdle()" 2> $TMP/told || fail "window.webkit, or the script of the page"
for line in "no such {\"day\":5} TypeError: inner ($url/app.js:2)" "from a function ($url/app.js:3)" "ReferenceError: Can't find variable: missing ($url/app.js:6)" \
    "Unhandled rejection: Error: refused ($url/app.js:8)" "Unhandled rejection: without an error" "[object Object] 1 null ($url/app.js:12)" "in a frame" "\"30000000 bytes\" {\"inner\":\"8 bytes\"}" "xxx"; do
  for i in {1..100}; do
    skyroom logs WebTest -p $PROFILE | grep -qF "[web page] error: $line" && continue 2
    sleep 0.1
  done
  fail "no \"$line\""
done
skyroom logs WebTest -p $PROFILE | grep "a word" && fail "console.log"
skyroom eval WebTest -p $PROFILE 1 2>> $TMP/told
grep -qF "the app logged an error: [web page] no such" $TMP/told || fail "what eval tells: $(<$TMP/told)"

# an app that removes all message handlers ends it, and the page doesn't notice
skyroom eval WebTest -p $PROFILE <<'JS' || fail "a page whose handler is gone"
const controller = ['keyWindow', 'rootViewController', 'web', 'configuration', 'userContentController'].reduce((o, name) => objc.send(o, name), objc.send('UIApplication', 'sharedApplication'));
objc.send(controller, 'removeAllScriptMessageHandlers');
await web.evaluate(() => { console.error('after'); });
await sleep(300);
expect(await web.title()).toBe("ReferenceError: Can't find variable: missing");
JS
