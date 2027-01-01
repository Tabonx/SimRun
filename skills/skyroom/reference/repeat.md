# Runs that repeat: saved data, the clock, the network

For screenshots to compare, a flaky test, or a screen that depends on the date:

```bash
skyroom state save MyApp start                                         # its data, to begin each run with
skyroom run --detach --headless --mute --record flow.har MyApp.app     # once, online; drive it through the flow
skyroom quit MyApp
skyroom state restore MyApp start
skyroom run --detach --headless --mute --clock manual --date 2026-01-31T09:30 --time-zone UTC \
  --seed 1 --replay flow.har MyApp.app
```

- **`--clock manual`** stops the app's time while no script waits. Animations take no time of yours, and equal steps give
  equal pixels. `await app.clock.runFor("05:00")` lets five minutes pass. `--date` alone only sets the date.
- **`--clock jump`** is for speed instead, and its runs don't repeat to the pixel in the middle of a motion.
- **`--replay`** answers HTTP requests from the recording and keeps the app offline. A recording has the usual
  credentials redacted, but not every secret, and it has the response bodies: look at it before you commit it.
  `--record` with the same file adds what is missing.
- **Which requests did it make?** `app.network.requests()` lists those of its `URLSession`, in any app.
- **Stub a response:** `app.route("**/v1/profile", { json: { name: "Ada" } })`, or fail it:
  `app.route("**/v1/**", route => route.abort())`. `--network slow` makes them slow.
- **Change a real response:** `app.route("**/v1/profile", async route => { const response = await route.fetch(); const json =
  await response.json(); json.name = "Ada"; await route.fulfill({ response, json }); })`
- **Offline:** `app.network.setOffline(true)` is Airplane Mode, also for `NWPathMonitor` and web views, and `false` ends
  it. `--network offline` launches the app so.
- **`skyroom state restore MyApp start --relaunch`** goes back to a saved point, such as signed in, in seconds. It
  replaces the profile's data. Without `--relaunch` the app is quit.
  All but `state import` works for macOS apps too.
- **`skyroom state list MyApp`** lists the saved ones, `skyroom state delete MyApp start` deletes one. Deleting the profile doesn't.
- **`skyroom state import com.example.MyApp start booted`** takes over the data the app has in a simulator (or its UDID).
- Something still differs? A web view keeps real time.
