# remote/: the runs on a phone, over WebRTC

The phone page is the overview for the time away from the Mac. It shows what crashed, the runs, and one run live. Any browser can open it.

Turn it on in the **Settings** (Let my phone see and use the runs), which show the link as a QR code, or with `simrun remote on`. The page is
at `http://<this Mac>.local:7810/#<access key>`. The setting is kept for later launches.

- **Crashes** are on top, of a person's runs and of agents'. One leaves when it is opened, on the phone or on the Mac, or when the app is run
  again: a person's by a person, an agent's by an agent. It opens with the reason, file and line, last picture, log and **Relaunch**. A run can be started
  again only while the server that ran it lives, because the record on disk has no arguments or environment.
- **The runs** are those of the server that serves the page. **Quit N Unused** lists what it quits.
- **A run** opens for looking. **Take Over** lets clicks, keys, Relaunch and Light or Dark through. That holds for this page only and ends when
  the page leaves the run or loses its connection. A person's own run needs no Take Over. An agent's commands work all the while.
- **When a run ends**, the page says how and goes back to the list. After Relaunch it goes on with the new run.

The rules are the Mac's: `overview.m` watches its own server with `SRWatch` (`hub/watch.h`), as the overview does, so what is unused and what is asked before a
quit are the same code. Relaunch asks as in a run's window (`whatEndingTakes:`), and `SRCrashes` (`interface/crashes.h`) knows which crashes have been seen.
A run that is open on a phone isn't cleaned up. Looking at it doesn't count as use, clicks and keys do.

```
browser                                        SimRun (the server)                    app
GET /  ─────────────────────────────────────▶  Contents/Resources/remote.html
GET /api/ice         (signed) ──────────────▶  the ICE servers
POST /api/connect    (signed) { offer } ────▶  SRRemotePeer: answer (non-trickle ICE)
◀═══▶ data channel (JSON) ═══════════════════  SRRemoteOverview: runs, crashes, logs, pictures
◀════ video track (RTP/SRTP, H.264) ═════════  SRRemoteStream ◀── frames (IOSurface) ── SR_MSG_FRAME
═════ clicks, keys, text ═══════════════════▶  SRSession -sendInput: / -sendText: ────▶ SR_MSG_INPUT / SR_MSG_TEXT
```

A page has one connection. Its video track is switched to the run that is open.

## When the server runs

While the setting is on, the server has no idle exit. The interface starts one at login, and within seconds after a server has ended by itself or was replaced by
a newer version (`interface/phoneserver.m`). It runs `simrun remote on` through `~/.local/share/simrun/current`, so it takes the same start lock as any other launch.
After `simrun stop` it stays stopped until the next launch, **Start Server** in the Settings, or login: the command leaves the file `<socket>.stopped`,
also when no server was running. If another program had its port when the server started, `simrun remote on` tries again. Without the
interface (no menu bar item and no login item) nothing starts it but a launch.

A server with a socket of its own (`SIMRUND_SOCKET`) shares the settings of the other servers of its kind, so it serves the page only after `simrun remote on`.

## Pieces

- **The page** is `resources/remote.html`, copied to `Contents/Resources/remote.html`. It is read from there on each
  `GET /`, so editing it in the built app shows on the next reload.
- **remote.m** holds the setting, the access key and the links, the routes, the encoder factory and the connected pages, at most 8.
- **overview.m** tells the pages what there is, and does what they ask. It watches only while a page is connected.
- **peer.m** is one per page: an `RTCPeerConnection`, the data channel, and the open run with its control and input.
  - **Sender settings:** degradation preference "maintain resolution"; at most 12 Mbit/s and 60 fps.
    It starts at 3 Mbit/s rather than WebRTC's 300 kbit/s, and congestion control takes it down from there.
  - **Resolution:** a 3x screen is sent at 2x (`scaleResolutionDownBy`; VideoToolbox scales as it encodes).
  - **Leaving a run**, giving it back and losing the connection lift the finger that is down and release the keys, the pinch and the marked text.
- **stream.m** is one per open run of a page. It is a session frame observer. Each frame is copied out of
  the app's display buffer into a pixel buffer of its own (a memcpy, about 1–2 ms for a 3x phone screen), and only then
  is the app's buffer released. WebRTC may keep a frame on its encoder queue for a while, which the app's buffers can't
  wait for (protocol.h: frame ownership). The copy goes to an `RTCVideoSource` made for screen content, which favours
  sharpness over frame rate.
  - If the copy queue is busy, a frame is skipped only when a newer one is already waiting, so the last frame of an
    animation is always sent.
  - While the app presents nothing, its last frame is sent again every 250 ms. This is how a viewer that has just
    connected, or asked for a key frame after a loss, gets a picture of a still screen.
- **http.m** is a small HTTP/1.1 server on Network.framework. It takes one request per connection, listens on every
  interface, and handles bodies up to 1 MB.
- **WebRTC** (`Contents/Frameworks/WebRTC.framework`) is linked by SimRun. It loads at every launch, remote control
  on or off: linking it added about 2.6 ms to a process's launch (median of 40 warm launches of a minimal Cocoa
  binary, 3.8 → 6.4 ms). Its threads (the peer connection factory) start only when remote control is first turned
  on. It is the prebuilt framework from [stasel/WebRTC](https://github.com/stasel/WebRTC), built from the official
  source without changes. `make` downloads release `154.0.0` into `vendor/`, checks its SHA-256, and copies the macOS
  slice, thinned to arm64. `make REMOTE=0` leaves remote control out: nothing is downloaded, and SimRun.app takes 6 MB
  instead of 17. To update it, change `WEBRTC_VERSION`, `WEBRTC_ZIP` and `WEBRTC_SHA256` in `src/host/host.mk` (the
  checksum is the one in that release's `Package.swift`).
- **server/phone.m** is what the server does for all this (`SRRemoteHost`).

## H.264 levels

Browsers offer H.264 at level 3.1 (720p), and WebRTC's default factory offers the same. For a phone screen at 2x or
3x, WebRTC then doesn't use H.264 at all: it falls back to VP8, encoded in software (libvpx; about 45–53 fps at full
size, at several times the bitrate). `peer.m` therefore rewrites the offer's H.264 formats to level 5.1
(`profile-level-id` ..33), and the encoder factory offers 5.1 to send. Browsers decode levels above what they offer,
so this is safe in practice. This was measured with an offer from WebRTC's own decoder factory, which offers the same
levels as browsers. Advertising 3.1 as well, without the rewrite, still gives VP8.

## Signaling

There is no trickle ICE. The page gathers its candidates (up to 2 s) and posts the complete offer. SimRun gathers its
own (up to 3 s) and answers with them, so one request sets up the connection. Over a LAN the answer took about
0.7 s, most of it waiting on the STUN server, and the first frame arrived about 0.8 s after the data channel opened.

ICE servers come from `SIMRUN_REMOTE_ICE`, a JSON array of `RTCIceServer` dictionaries:
`[{"urls": ["turn:turn.example.com:3478"], "username": "u", "credential": "p"}]`. The default is Google's public STUN
server, and `[]` means none (enough on a LAN or over Tailscale). The page uses the same list. Two Macs behind NATs
that can't reach each other directly need a TURN server.

## Access

- **Access key:** 128 random bits, kept in SimRun's defaults (`SRRemoteControlToken`). It goes in the link's fragment, which browsers don't send.
- **Signed requests:** the page doesn't send the key either. Every API request has `Authorization: SimRun <hex>`, the HMAC-SHA256 with the key of the
  path, a newline and the body, compared in constant time. An offer is answered once, so a copy of one is no use.
- **Over HTTP** go only the page, the ICE servers and the two ends' connection descriptions. Names, pictures, logs, crashes, input and the video go
  over the WebRTC connection, encrypted (DTLS, SRTP).
- **Without the link** one gets the page without any data, and 401 for the rest.
- **With an old link** it is the same. **New Link…** in the Settings (`simrun remote new-link`) changes the key and disconnects every page.
- **With the link** one can use every app of this server, read its logs and quit it. Scripts (`eval`), inspection, document pickers and the clipboard aren't exposed.
- **What this doesn't stop:** the page itself comes over plain HTTP. Somebody who can change the network's traffic, not only read it, can change the page
  and so get the key. Open it only on a network you trust, or over a VPN (Tailscale). Don't forward the port.

## Messages on the data channel

A run goes by its launch ID. Coordinates are points in the app's screen; keys are Mac virtual key codes with `NSEvent` modifier flags,
as the window sends them (protocol.h).

Page → SimRun, about the runs:

| message | what it does |
|---|---|
| `{ t: "open", run }` | shows this run; without `run`, none (the list) |
| `{ t: "control", on: 1 \| 0 }` | Take Over, Give Back |
| `{ t: "quit", run, sure }` | quits it, or asks first |
| `{ t: "quit-unused", runs }` | quits those of them that are still unused |
| `{ t: "relaunch", run, sure }` | one that runs has to be open and in control; may ask first |
| `{ t: "appearance" }` | light or dark, for the open run in control |
| `{ t: "crash", run }` | its details; it has been seen now |
| `{ t: "log", run, size }` | the last 64 KB of its log, unless it still has this size |

Page → SimRun, for the open run, dropped while only looking:

| message | becomes |
|---|---|
| `{ t: "touch", p: 0 \| 1 \| 2, x, y }` | `SR_IN_TOUCH_BEGAN` / `MOVED` / `ENDED` (one finger) |
| `{ t: "key", d: 1 \| 0, k, m }` | `SR_IN_KEY_DOWN` / `UP` |
| `{ t: "text", k: 1 \| 2 \| 3, s, l, n }` | `SR_MSG_TEXT`: insert, mark (selection `l`, `n` in the marked text), unmark |
| `{ t: "scroll", x, y, dx, dy }` | `SR_IN_SCROLL` without phases: mouse-wheel scrolling |
| `{ t: "pinch", x, y, m, p }` | `SR_IN_GESTURE` magnify (`p`: NSEventPhase) |

SimRun → page:

| message | what it says |
|---|---|
| `{ t: "runs", ready, runs, crashes }` | everything in the list, whenever it changes |
| `{ t: "picture", run, jpeg }` | a run's small picture (base64) |
| `{ t: "screen", run, w, h }` | the open run's size; its video follows |
| `{ t: "control", run, on, own }` | whether the page controls it; `own`: a person's run |
| `{ t: "text", run, focused, x, y, w, h }` | whether a text input has focus, and where its caret is |
| `{ t: "ended", run, text }` | the open run has ended, and how |
| `{ t: "ask", title, text, button, then }` | a question; on yes the page sends `then` |
| `{ t: "relaunching", run }`, `{ t: "relaunched", run, as \| text }` | the new run's ID, or why there is none |
| `{ t: "crash", id, why, where, relaunch, jpeg, … }` | a crash's details; only `id` if there is no record of it |
| `{ t: "log", run, size, text \| note }` | the log, or why there is none |
| `{ t: "say", text }` | something to tell the person |
| `{ t: "bye", reason }` | the page is being disconnected |

The page:
- **Keys and text:** it follows the window's rule for text. While a text input has focus, what types arrives as text
  through a hidden textarea placed at the app's caret: commits, and composition as marked text. Keys that don't type
  (arrows, Return, ⌘ shortcuts) still arrive as keys. Off a Mac, Ctrl is sent as ⌘. Held keys aren't repeated,
  because UIKit repeats them itself.
- **Wheel and pinch:** the wheel is sent as scrolling; with Ctrl, which is how browsers report a trackpad pinch, it is
  sent as a pinch.
- **Touch screens:** while a text input in the app has focus, a Keyboard button in the header brings up the soft
  keyboard ([below](#the-soft-keyboard)). It goes when the app's text input loses focus, and the page shrinks the
  app's screen to fit above it while it's up.

## The soft keyboard

A browser brings up its soft keyboard only for a focus done while it handles the user's tap. That's before the tap has
reached the app, so the page can't bring it up when the app says that a text input took focus (its report comes
100–250 ms after the tap on a LAN, and seconds after the first tap into a field in a freshly launched app). Measured in iOS
WebKit (WebTest's WKWebView in SimRun, the iOS 27.1 runtime), by whether `-[WKContentView _hasFocusedElement]`
became true:

| where the page calls `focus()` | input session |
|---|---|
| synchronously in `click`, or in a microtask of it | yes |
| synchronously in `touchend` or `pointerup` | no (the focus doesn't stick: iOS's mouse events after the tap take it) |
| in a timer from `click` or `touchend`: 100, 300 or 900 ms, nested, chained, `requestAnimationFrame` | no |
| from native code with no tap (the control) | no (the element has DOM focus, but no keyboard) |

So the soft keyboard comes up with the Keyboard button, a tap of its own, which the page shows while the app says a
text input has focus. (Bringing it up by itself would take the app telling the page ahead of time where its text
inputs are, so that a click on one could focus the page's input in the tap. That was tried and worked in WebKit, but
was left out: the button is simpler and doesn't guess.) Once it's up:
- The screen's `mousedown` is cancelled, so a tap elsewhere in the app (which keeps its text input focused) doesn't
  take the keyboard away.
- The keyboard goes away when the app says no text input has focus.
- If the user put it away while the app's field still has focus, the button brings it back (it blurs and focuses the
  input in the tap).

Android keyboards send nothing for Backspace in an empty field, so on touch screens the input holds a zero-width space
for it to delete.

## Testing

`tests/checks/phone.sh` runs `tests/remote/test_remote.py` against a copy of SimRun with a bundle ID, and so settings, of its own. `remotetest <link>` is the page without a browser:
it sends its input's lines and prints what comes.

To look at the page, make such a copy too. `simrun remote on`, `off` and `new-link` in `tools/sandbox` change the settings of SimRun Dev, which all checkouts share, not those of your own SimRun.
Any browser at the size of a phone will do, also headless Chrome.

The keyboard was checked (and the table above measured) in iOS WebKit with WebTest showing the page: `simrun run --headless --set keyboard=software
build/apps/WebTest.app 'http://localhost:7899/#<key>'`, taps with `simrun eval WebTest 'await app.tap(x, y)'`, and
`objc.send(objc.send(web, "_currentContentView"), "_hasFocusedElement")` for whether WebKit started an input session.
WebKit in SimRun draws the stream's video black (the data channel works), so the page's screen box locates the app.

## Not done yet

- **Multi-touch from a touch screen:** the protocol carries one finger. Two-finger gestures from a phone browser need
  a finger index in `sr_input_msg_t`.
- **Audio:** the app talks to the Mac's coreaudiod directly. Streaming it would need a CoreAudio process tap on the
  app's pid, as an Opus track.
- **Viewer indicator:** a "being viewed" marker in the app's window.
- **HTTPS:** the page is served over plain HTTP only ([Access](#access)).
- **Browsers:** the page was tested in Chrome, and in iOS WebKit inside SimRun (which shows no video). Safari on a real
  iPhone, Android Chrome and Firefox haven't been tried.
