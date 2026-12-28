# The paired iPhone and Apple Watch

SimRun is one iPhone, the simns of its own iOS runtime, and one Apple Watch, that of the first watchOS runtime used. They are
paired as CoreSimulator pairs simulated devices, with the runtimes' own daemons, and `WCSession` works between an iPhone app and
its Watch app. `make check CHECK=watchconnectivity` tries messages, contexts, user info and files both ways.

Each device has its own UDID and data directory (`<data>/Devices/AppleWatch` for the watch). Apps' containers stay in
`<data>/Containers` for both.

## Pairing (`device/pairing.m`)

The watch comes up with the first watch app. Then:

1. **The relay.** Each device's `ids_simd` serves `com.apple.IDSSimRPC.local`, raw MIG with message ID 1000. SimRun looks it up in
   each simns and registers it in the other as `com.apple.IDSSimRPC.remote.<UDID>`.
2. **simpair** runs in each device with the other's UDID: `IDSSimulatorLocalPairingTransportConnect`, `…TransportResume` (EALREADY
   if it was never suspended), then `NRPairedDeviceRegistry`'s `-pairWithSimulator:withQueue:withCompletion:`, or
   `-switchToSimulator:` if it paired before. That takes the entitlement `com.apple.nano.nanoregistry.pairunpairobliterate`, which
   a Simulator process has in `__TEXT,__entitlements`. The completion comes through the main run loop.
3. **nanoregistryd** on each side adds the peer to `ids_simd` and exchanges the devices' properties, about 2 s.

The pairing is kept in each device's data. The relay's ports are registered again at each start.

## WatchConnectivity

`wcd` asks LaunchServices, AppConduit and Carousel. With the real lsd every app waits for it on its main thread, and hung while it
started. So `wcd.dylib` answers in `wcd`:

| What wcd asks | Without an answer | `wcd.dylib` |
|---|---|---|
| the client's bundle ID (`wc_connectionBundleID`) | the connection is refused, `activate()` never completes | from the `.app` its executable is in |
| its communication ID, the iPhone app's bundle ID | a watch app that connects before the pairing keeps its own ID for good | known at once |
| the installed apps (`WCDRetrieveInstalledAppsListOperation`) | no counterpart | the watch apps SimRun has seen (`<data>/Devices/WatchApps.plist`) |
| an app's data container | transfers go nowhere | its `HOME` |
| on the watch: the app's UI state (gizmoappd) | not reachable | a running app is in the foreground |
| on the watch: whether the app is privileged, and location authorization | the session never activates | no, none |

**User info and files** go over IDS as resources. In the Simulator IDS reads the file into the message and hands it to the
receiver's delegate as a *message* (`-service:account:incomingMessage:fromID:context:`, the path in
`ids-message-resource-transfer-url`). `wcd` implements only the resource method, and IDS skips a delegate without the message
method, so transfers vanish without a log, in a CoreSimulator device too. `wcd.dylib` adds the message method.

WatchConnectivity doesn't deliver an application context equal to the last one, which persists. The test apps tag every payload
with a new value.

## Not supported

- iPhone apps on other iOS runtimes aren't paired. Until a watch app has run, an iPhone app's session isn't either.
- Nothing is launched for a message: both apps have to run.
- A Watch app in a device build isn't converted, so it doesn't run.
- Complication user info and WatchConnectivity in profiles are untested. Transfers go to the default container.
