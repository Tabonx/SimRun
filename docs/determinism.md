# Repeatable runs: clock, seeds, network and saved states

**Status: working.** An app can run at a chosen date on a clock that stands still until a script lets time pass, with
random numbers from a seed and its HTTP requests answered from a recording. Two such runs draw the same pixels. Its
data can be saved and put back in an instant.

```bash
simrun state save MyApp signed-in
simrun run --detach --headless --mute --record flow.har MyApp.app        # once, online
simrun quit MyApp
simrun state restore MyApp signed-in
simrun run --detach --headless --mute --clock manual --date 2026-01-01T12:00:00Z --time-zone UTC \
  --seed 7 --replay flow.har MyApp.app
simrun eval MyApp -f flow.js
```

`tests/determinism/epoch.py` does this with Epoch, a large SwiftUI app: 11 screens in each run, offline. In 36 runs (four
batches, load average 4 to 37) 395 of 396 screenshots were the same bytes as in the batch's other runs. In the last one,
185 pixels of glass were off by 1 of 255.

The script takes no longer than on the Mac's clock: 17.9 s against 20.9 s (median of 3, load 20 to 54). The launch takes
3.7 s instead of 2.0 s.

## The clock

| Option | |
|---|---|
| `--clock manual` | Time passes only while a script waits. |
| `--clock jump` | Time passes as usual, but jumps ahead while a script waits and nobody has anything to do. |
| `--clock 10` | Time passes ten times faster than it does (up to 100), with `--clock 0.1` ten times slower. The setting [`animations`](fidelity.md#the-speed-of-animations) slows only what moves. |
| `--date <date>` | The app starts at this date. Without `--clock` time then passes as usual. |
| `--time-zone <name>` | The app's time zone, also the one `--date` is read in. `simrun set <app> time-zone=…` changes it later ([fidelity.md](fidelity.md#settings)). |

Everything in the app follows: `Date`, `Timer`, `Task.sleep`, dispatch timers and waits with a timeout, `Thread.sleep`,
`CADisplayLink`, UIKit's, SwiftUI's and Core Animation's animations. The network and TLS keep the real time, so
certificates stay valid in any year.

Scripts have `app.clock`, after Playwright's `page.clock`:

| | |
|---|---|
| `now()`, `rate()` | the app's date; its speed, 0 for a manual clock |
| `await runFor(ms \| "mm:ss" \| "hh:mm:ss")` | let that much time pass; every timer fires on its way |
| `await fastForward(span)` | jump ahead, as after the Mac slept: timers that came due fire once |
| `await setFixedTime(date)` | `Date` stands still at that date, timers go on |
| `await setSystemTime(date)` | change the date, as the user can in Settings |
| `pause()`, `resume(rate)` | stop the clock, let it run |
| `timers(within)` | what is due next, and whose it is |

An hour of an idle app passes in less than a minute with `runFor("01:00:00")`.

### On a manual clock

- `sleep`, `expect`, actions and `waitForIdle` let the app's time pass, not yours. There are no motions to wait for, so
  there is no option to skip animations.
- An action ends once the app has come to rest, at the next half second of the app's time. So the next one starts on the
  same frame in each run.
- The launch ends 5, 10, 15 or 20 s into the app's time: half a second after its last frame, rounded up.
- The caret doesn't blink.
- SwiftUI draws on the main thread only.

### On a clock that jumps

A script on the Mac's clock mostly waits: for animations, for `waitForIdle`'s quiet time, for a poll. `--clock jump` leaves
that out. All else is as on the Mac's clock: the app computes, draws every frame and asks the network at its own speed.

- **When it jumps** (`jump.m`): a script waits, no thread of the app runs, and no answer is awaited from the GPU, a daemon
  or the network. Then the clock goes to the next timer. The kernel tells in half a microsecond whether a process runs
  (`proc_pidinfo`), so an animation loses only its pauses between frames.
- **Long jumps want longer stillness**, a hundredth of the jump, 20 us to 2 ms: a block on its way to a new thread shows
  in none for some microseconds.
- **A timeout of `waitFor`, `expect` or an action** also takes as long in real time. What comes from outside unseen, a
  WebSocket for one, gets all the time it was given.
- **AttributeGraph** prepares SwiftUI's types on a thread of its own for a second or more after a launch. Nobody waits for
  it, so the clock doesn't.
- **`simrun test --clock jump`** has the test runner and the app share one clock, in a file they both map
  (`CLOCK_SHARED`). It jumps when both only wait ([xctest.md](xctest.md#skipping-the-waits)). It stands still while
  SpringBoard or another helper process starts. SpringBoard is on that clock too, for the app draws its layers and says
  when their animations end.
- **A daemon's answer** is awaited for 30 s of real time, and a permission's for 2 s, as an alert may be up. An app that asks
  whether it may send notifications has the clock wait the 30 s if nobody answers.
- 14 screens of Epoch, each launched, waited for and photographed, three of them scrolled to the end: the
  waiting and scrolling takes 11 s instead of 63 s, and the pictures are the same but for the clock in the status bar.
- Runs don't repeat to the pixel in the middle of a motion. For that take a manual clock.
- **A web view's processes** count as the app's, and the clock waits while a page loads. What the page itself waits for
  later, a `setTimeout` or a `fetch`, takes real time and isn't seen.
- A WebSocket and Network.framework aren't watched. The app's own timeouts for them may be up early.

### Motion

```bash
simrun eval MyApp --video push.mp4 --sheet push.png 'await app.getByText("Details").tap()'
```

`eval --video` films the app while the script runs, `--sheet` puts up to 24 frames of that in one image, each with its
time, more where more changes. Both start with the first change on screen and end with the last.

A frame has the time at which the app presented it by its own clock. So on a manual clock a film has every frame, 16.7 ms
apart, however busy the Mac is. On the Mac's clock it also shows the app's stutter, and what the load on the Mac adds.

### How it works

`determinism.dylib` (`src/sim/shims/determinism`) is inserted only into apps launched with a clock, a date or a seed. It
interposes the functions that tell the time or wait for it.

On a manual clock, time goes from one timer to the next. Before each step the library waits until the app is **at
rest** (`rest.m`): no thread runs, and no answer is awaited from the GPU, a daemon or the network. So all that one timer
sets off happens before the next one is due. The frameworks needed more than that:

- `-[MTLCommandBuffer commit]` returns when the GPU is done, and the GPU's timestamps are the app's time. Core Animation
  plans its frames by them.
- Work handed to a dispatch queue shows in no thread until the kernel provides one. An empty block sent through the global
  queues, and through a serial queue of each class, shows when it has started.
- UIKit's animation thread waits for the main thread with a timeout of a few milliseconds. Timeouts are up by the app's
  time.
- A dispatch thread of a low class, such as the one that loads UIKit's accessibility, may get no processor for a minute on a busy Mac.
  The clock lends one that it waits for a higher priority. The kernel refuses that for the app's other threads.
- A timer fires 0.5 us late. Run loops keep dates in doubles, and Core Animation ignores an animation's end that comes a
  rounding error too early.

`DETERMINISM_VERBOSE=1` logs why the app isn't at rest, `2` each step with the number of frames so far. Two such logs
show where two runs part.

### What still differs

- **Web views.** WebKit's processes keep real time.
- **An app that never rests.** One that polls or computes without end gets 15 s of CPU time, then 1 s per step. The log
  says so.
- **`pthread_cond_timedwait`** and a library's own `usleep` take real time.

## Randomness

With `--seed <number>`, `arc4random`, `SystemRandomNumberGenerator`, `UUID()` and `SecRandomCopyBytes` give the same
numbers in every run, and Swift's `Set` and `Dictionary` keep their order. TLS keeps real randomness.

Each place in the app's code that asks has a sequence of its own. So the order in which threads ask doesn't matter.

## The network

| Option | |
|---|---|
| `--record <file.har>` | Write each HTTP request with its response to a HAR 1.2 file, one entry per line. |
| `--replay <file.har>` | Answer from the file. A request that isn't in it fails. |
| both, with the same file | Answer from the file. A request that isn't in it goes to the network and is added, unless it fails, with status 429 or from 500. |
| `--network offline` | No network. |
| `--network slow` | 400 ms before each response, 50 kB/s. |
| `--network latency=<ms>,rate=<kB/s>` | Other conditions. |

- There is no proxy and no certificate to install. A `URLProtocol` in each `URLSession` sees requests before they are
  encrypted.
- Credentials are recorded as `REDACTED`: headers such as `Authorization`, `Cookie` and API keys, and the usual names in
  queries, forms and JSON (`access_token`, `password`). **Other personal data stays.** Look at a recording before you
  share it. `NETWORK_RECORD_SECRETS=1` keeps everything.
- The nth request with the same method, URL and body gets the nth recorded response, later ones the last. If no body
  matches, method and URL are enough.
- While replaying or offline, nothing else gets out either: WebSockets, Network.framework, sockets and web views can only
  connect to this Mac. Names are still looked up.
- WebSockets, Network.framework, background sessions and web views are not recorded, routed or slowed down.

### Offline

An app that is offline is where Airplane Mode would put it, from the launch with `--network offline` or when a script says
so:

- `NWPathMonitor` reports `unsatisfied`, for the reason `notAvailable` and without interfaces, then `satisfied` again.
  `SCNetworkReachability` agrees.
- Connections that were open end. A request on its way fails.
- A new request fails with -1009, or waits if its session has `waitsForConnectivity`, and goes out once the network is
  back. What the app's `URLCache` has is still answered.
- A web view fails to load.
- This Mac stays within reach of sockets, Network.framework and web views, as a device is of itself. But a `URLSession` request to
  `localhost` fails with -1009 at once, because a server there usually stands in for one far away.

This is iOS's own doing. In a Simulator process Network.framework asks the kernel for a route to the destination, and asks
again when configd says that the network has changed. `http/offline.m` answers that there is none, except to this Mac, and has it
ask again in the app and in its web views' processes. While a script routes requests, or the app records or replays them,
`URLProtocol` answers instead: a request fails with -1009 at once, also one that would wait or is in the cache.

A background session goes on, because nsurlsessiond is shared by all apps.

Scripts can answer requests, as in Playwright:

```js
app.route("**/v1/profile", { json: { name: "Ada" } });
app.route(/\/images\//, route => route.abort("timedout"));
app.route("**/v1/list*", async route => { await sleep(500); await route.continue(); });
app.route("**/v1/title", async route => {   // the real answer, changed
  const response = await route.fetch(), json = await response.json();
  json.title = "x";
  await route.fulfill({ response, json });
});
app.unroute();
app.network.setOffline(true);
app.network.setConditions({ latency: 2000, bytesPerSecond: 10000 });
app.network.requests("**/v1/**");     // { method, url, status | error, from, ms }
```

`requests` lists those of any app since its launch, the last 2000. `from` is `network`, `cache` (the app's `URLCache`),
`recording`, `route` or `none`: the app was offline. One still on its way has only `method` and `url`.

`waitForIdle` waits for requests too. Not for what analytics and crash reporters send home (`IsTelemetry` in `http.m`): no screen shows the answer.

## Saved states

```bash
simrun state save MyApp signed-in           # also while it runs
simrun state restore MyApp signed-in --relaunch
simrun state import com.example.MyApp seeded booted   # the data it has in a simulator: a UDID, or booted
simrun state list MyApp
simrun state delete MyApp signed-in
```

A state is all of a profile's data: its container with the preferences, its app groups and its keychain items. The next
launch sees exactly that. It can be restored into another profile (`-p`).

- States are APFS clones, in `States/<bundle ID>/<name>` of the data directory. They take no space until something
  changes. Saving and restoring take 13 ms each (median of 3, load 7).
- A running app is stopped for the moment of saving, and quit before restoring.
- cfprefsd keeps preferences in memory and would write them back over the restored files, so it is stopped. It starts
  again when an app needs it.
- An imported state has no keychain items: the simulator's keychain is encrypted. Restoring it removes those the app has.
- The default profile shares its app groups with other apps. Restoring there replaces those that the app or its
  extensions made, for the other apps too.

## Why not a checkpoint of the process

`fork` is the only way to copy a running process that macOS offers without root. Tried on Epoch from inside:

| | Epoch | its copy, 7.5 ms later |
|---|---|---|
| threads | 16 | 1 |
| Mach receive rights | 101 | 3 |
| Mach send rights | 255 | 6 |
| GPU | works | a command buffer never completes |

UIKit, Core Animation and Metal live in what is lost: their threads, ports and connections to the window server, the GPU
and daemons. Nothing in user space can recreate those under the same names in another process.

The closest useful thing is `state restore --relaunch` with an argument or URL that opens the right screen. Epoch is
usable again after 3.0 s, and a script has found an element of its show page after 6.0 s (median of 5, load 4). About
half of that is UIKit loading its accessibility support, once per launch.

## Tests

- `python3 -m unittest discover -s tests/determinism`, after `make core build/apps/RepeatTest.app`.
- `python3 tests/determinism/epoch.py <Epoch.app> --runs 4` compares its screenshots. It exits 1 if any two runs differ.
