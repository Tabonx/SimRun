# Repeatable runs

An app can run at a chosen date on a clock that stands still until a script lets time pass, with random numbers from a seed and
its requests answered from a recording. Two such runs draw the same pixels. How to use it is in the skill's
[repeat.md](../skills/skyroom/reference/repeat.md), `app.clock` and `app.route` in
[api.md](../skills/skyroom/reference/api.md#time).

## The clock

`determinism.dylib` is inserted only into apps launched with a clock, a date or a seed. It interposes the functions that tell the
time or wait for it. `Date`, timers, `Task.sleep`, dispatch, display links and animations follow. The network and TLS keep the
real time, so certificates stay valid in any year.

### On a manual clock

Time goes from one timer to the next. Before each step the library waits until the app is **at rest** (`rest.m`): no thread runs,
and no answer is awaited from the GPU, a daemon or the network. An action ends at the next half second of the app's time, the
launch at 5, 10, 15 or 20 s. The caret doesn't blink, and SwiftUI draws on the main thread only. What it took:

- `-[MTLCommandBuffer commit]` returns when the GPU is done, and the GPU's timestamps are the app's time. CoreAnimation plans its
  frames by them.
- The clock stands still while CoreAnimation's render server answers a message (`rest.m`), and from when it asks to draw a frame
  until it has (`pace.m`). On a busy Mac its thread waits for locks and shaders, and a clock that takes that for rest is
  hundreds of milliseconds further within ten.
- Work handed to a dispatch queue shows in no thread until the kernel provides one. An empty block sent through the queues shows
  when it has started.
- UIKit's animation thread waits for the main thread with a timeout of a few milliseconds. Timeouts are up by the app's time.
- A dispatch thread of a low class may get no processor for a minute on a busy Mac. The clock lends one that it waits for a higher
  priority.
- A timer fires 0.5 us late. Run loops keep dates in doubles, and CoreAnimation ignores an animation's end that comes a rounding
  error too early.

`DETERMINISM_VERBOSE=1` logs why the app isn't at rest, `2` each step. Two such logs show where two runs part.

A wait that shows nowhere, as for a lock, can be forced with `poll`. Not with `usleep`: the clock knows of a sleep under a second
and waits for it.

### On a clock that jumps

All is as on the Mac's clock, but while a script waits, no thread runs and no answer is awaited, the clock goes to the next timer
(`jump.m`). `proc_pidinfo` tells in half a microsecond whether a process runs.

- Long jumps want longer stillness, a hundredth of the jump, 20 us to 2 ms: a block on its way to a new thread shows in none for
  some microseconds.
- A timeout of `waitFor`, `expect` or an action also takes as long in real time.
- AttributeGraph prepares SwiftUI's types on a thread of its own for a second or more after a launch. The clock doesn't wait for
  it.
- A daemon's answer is awaited for 30 s of real time, a permission's for 2 s, as an alert may be up.
- `skyroom test` has the runner and the app share a clock in a file they both map (`CLOCK_SHARED`). It stands still while a helper
  starts. SpringBoard is on it too, as the app draws its layers.
- A web view's processes count as the app's while a page loads. Later a page's `setTimeout` and `fetch` take real time and aren't
  seen, so in a test the clock doesn't jump while a page is on the screen. One that isn't there goes unseen. A WebSocket and
  Network.framework aren't watched.

### Motion

`eval --video` and `--sheet` give a frame the time at which the app presented it by its own clock. So on a manual clock a film
has every frame, 16.7 ms apart, however busy the Mac is. On the Mac's clock it also shows the stutter that the load on the Mac
adds. A macOS app has only the Mac's clock, and a frame the time at which SkyRoom got the picture of its windows.

The app tells SkyRoom of each touch of the script and of the mouse, with the time, and `recorder.m` draws them into the film.
So screenshots don't have them. While they move over a screen that stays as it is, and the app sends no frame, the last one is
written again.

### What still differs

- Web views keep real time. Each look at a page lets frames of the app's time pass until the page is drawn: mostly one, but more while
  the page is slow or still empty.
- `pthread_cond_timedwait` and a library's own `usleep` keep real time too.
- An app that never rests gets 15 s of CPU time, then 1 s per step. The log says so.

## Randomness

With `--seed`, `arc4random`, `SystemRandomNumberGenerator`, `UUID()` and `SecRandomCopyBytes` repeat, and `Set` and `Dictionary`
keep their order. TLS keeps real randomness. Each place in the app's code that asks has a sequence of its own, so the order in
which threads ask doesn't matter.

## The network

A `URLProtocol` in each `URLSession` sees requests before they are encrypted. There is no proxy and no certificate.

- A recording is HAR 1.2, one entry per line. Credentials are `REDACTED`: the usual headers, and the usual names in queries, forms
  and JSON. **Other personal data stays.**
- The nth request with the same method, URL and body gets the nth recorded response, later ones the last. If no body matches,
  method and URL are enough.
- With `--record` and `--replay` of one file, a request that isn't in it is added, unless it fails, with status 429 or from 500.
- While replaying or offline, nothing else gets out either: WebSockets, sockets and web views reach only this Mac.
- WebSockets, Network.framework, background sessions and web views are not recorded, routed or slowed down.
- `waitForIdle` waits for requests, but not for what analytics and crash reporters send (`IsTelemetry` in `http.m`).

**Offline** is where Airplane Mode would put the app, and iOS's own doing: in a Simulator process Network.framework asks the
kernel for a route, and again when configd says that the network has changed. `http/offline.m` answers that there is none, except
to this Mac. While a script routes requests, or the app records or replays, `URLProtocol` answers instead, with -1009 at once. A
`URLSession` request to `localhost` fails too, because a server there usually stands in for one far away. A background session
goes on, as nsurlsessiond is shared.

## Saved states

A state is an APFS clone of a profile's container with its app groups and keychain items, in `States/<bundle ID>/<name>` of the
data directory. Saving and restoring take 13 ms.

- cfprefsd keeps preferences in memory and would write them back over the restored files. So it is stopped, and starts again when
  an app needs it.
- An imported state has no keychain items, as the Simulator's keychain is encrypted. Restoring it removes those the app has.
- A macOS app has all its data in its container, so its state is a clone of that alone. No `cfprefsd` has its preferences.
- The default profile of iOS apps shares its app groups with other apps. Restoring replaces those the app or its extensions made, for the
  others too.

**Why not a checkpoint of the process:** `fork` is the only copy macOS offers without root. It keeps 1 of 16 threads and 3 of 101
receive rights, and a command buffer never completes. UIKit, CoreAnimation and Metal live in what is lost. `state restore
--relaunch` with a URL that opens the right screen is the closest useful thing.
