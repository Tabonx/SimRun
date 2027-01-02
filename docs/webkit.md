# Web views

A `WKWebView` needs three helper processes: WebContent, Networking and GPU. On iOS they are ExtensionKit extensions, which
LaunchServices finds and RunningBoard launches. SkyRoom has neither, so the webkit module (`shims/app/webkit/`) starts them itself.

## How WebKit starts them

| Extension | WebKit asks BrowserEngineKit for |
|---|---|
| WebContentExtension.appex, and its CaptivePortal and EnhancedSecurity variants | `+[BEWebContentProcess webContentProcessWithInterruptionHandler:completion:]`, `…WithBundleID:…` |
| NetworkingExtension.appex | `+[BENetworkingProcess networkProcessWithInterruptionHandler:completion:]` |
| GPUExtension.appex | `+[BERenderingProcess renderingProcessWithInterruptionHandler:completion:]` |

They are in the runtime's `System/Library/ExtensionKit/Extensions`. Of the returned process WebKit uses
`makeLibXPCConnectionError:`, `grantCapability:error:`, `invalidate` and `createVisibilityPropagationInteraction`. The
executable's entry point is `NSExtensionMain`, `main` never runs.

## SkyRoom's way

- Once BrowserEngineKit is loaded, which is often late, the launchers are replaced. A launch forks the extension from a template
  ([launch.md](launch.md)), or spawns it, in the app's own simns namespace, so it reaches the app's render server and the host's
  services.
- In the extension `NSExtensionMain` is interposed. It makes an anonymous listener whose peers go to WebKit's
  `ExtensionEventHandler`, sends its port to a handshake name, and runs the main CFRunLoop. `dispatch_main` would never service
  WebKit's main `RunLoop`. `WKProcessExtension`'s `sharedInstance` stays nil, so `lockdownSandbox` does nothing.
- An extension that dies without `invalidate` calls the interruption handler, so the app gets `webViewWebContentProcessDidTerminate:`.
- **LaunchServices' database.** The Networking process forwards lsd's database to every WebContent process, which waits up to **5
  s** for it before its first load. In the extensions `getSystemContentDatabaseObject4WebKit:` and
  `addDatabaseChangeObserver4WebKit:` hand out an empty one at once.
- **Types of files.** WebKit shows a page from a file (`loadFileURL:allowingReadAccessToURL:`) only if it knows the MIME type, which
  lsd would tell. The extensions get it from `types.m`, as apps do.
- Tiles are IOSurfaces of the GPU process. They are real surfaces of the Mac, so the app's render server draws them.

## Taps on a page

- A tap on a page that isn't drawn yet is lost (`-[WKContentView _commitPotentialTapFailed]`), in the Simulator too. The first
  page in a new profile takes 150 to 350 ms from the end of its load to its first frame.
- For about 300 ms after a field gets the focus, UIKit animates the scroll view's bounds and gives touches to it instead of the
  page. A script's tap waits (`axtap.m`).

The log of a working page has `XPC_ERROR_CONNECTION_INVALID` from the WebContent process, and failures to reach RunningBoard, pkd
and fontservicesd.

## Web inspector

`skyroom webinspector` starts the runtime's webinspectord and prints its Unix socket, which is what `RWI_LISTEN_SOCKET` names in a
booted Simulator. launchd_sim listens on it and starts webinspectord with the first client. Here `webinspectord.dylib` answers
`launch_activate_socket`. webinspectord ends when its last client leaves, so the library stays connected as one. Safari's Develop
menu is untried.

## Not supported

- WebKit's own sandbox, memory limits and capability grants. The helpers have the app's rights.
- Media capture, Web Push and Apple Pay are untested and likely broken.
- "Open in app" for universal links finds nothing.
