# The app's scene

A scene-based app gets its `UIWindowScene` from SpringBoard, over XPC. The scenes module (`shims/app/scenes/`) plays that host
inside the app, at the level of the FrontBoardServices protocol, so all of UIKit's scene machinery runs for real.

## How UIKit gets a scene

```
UIApplicationMain
 └ _UIApplicationMainPreparations
     BKSDisplayServicesStart()            → GSSetMainScreenInfo(pixelW, pixelH, scale, orientation)
     FBSWorkspaceInitialize(options)      a C function called across images, so it can be interposed
        an FBSWorkspaceScenesClient per host, over a BSServiceConnection to com.apple.frontboard.systemappservices
 └ -[UIApplication _run] → didFinishLaunching, which needs no scene → the run loop
host → app (FBSWorkspaceServiceServerInterface, implemented by FBSWorkspaceScenesClient):
     createSceneWithIdentity:parameters:transitionContext:completion:
        → -[UIApplication workspace:didCreateScene:withTransitionContext:completion:] → scene:willConnectToSession:options:
     sceneID:updateWithSettingsDiff:transitionContext:completion:      size, orientation, foreground
     sceneID:destroyWithTransitionContext:completion:, sendActions:
app → host (FBSWorkspaceServiceClientInterface):
     sceneID:didUpdateClientSettingsWithDiff:transitionContext:completion:     the layers to show, status bar style
     requestSceneWithOptions:completion:, …
```

**Every `sceneID:` argument is an `FBSSceneIdentity`,** not a string.

## The host in the app

1. After the real `FBSWorkspaceInitialize`, the module makes an `FBSWorkspaceScenesClient` by hand, with `class_createInstance`
   and ivars. Its initializers and handshake are `objc_direct` and can't be messaged. The ivars are what a completed handshake
   leaves: a fake connection, and a fake remote target, with which messages skip the pending queue.
2. `_hostEndpoint` is a null endpoint of the workspace service. `FBSSceneIdentityToken` asserts that there is one.
3. On the workspace's queue it calls `createSceneWithIdentity:…`. A nil workspace identifier asserts. The scene must carry the
   display configuration of a screen that UIKit has, or UIKit makes another `UIScreen`. `persistenceIdentifier` becomes the
   session's `persistentIdentifier`. `FBSWorkspaceInitialize` returns only then, so the first pass of the run loop connects the
   scene. XCTest starts an app's tests one pass after `didFinishLaunching`, and they expect its window.
4. Updates are diffs of the settings (`SRScenesUpdate`, `SRScenesSend`). URLs and user activities go into the transition context.
5. The client settings' `layers` are the CAContext IDs that a host must show. The render module does.

**The frame is in the display's portrait space.** Rotation is only `interfaceOrientation` and its resolver. A landscape frame
together with landscape gives the wrong result.

Rejected: running FrontBoard's server in the app, which needs RunningBoard identities and a shell for the same message, and faking
`UIScene` objects, which UIWindowScene's use of `FBSScene` everywhere rules out.

## What else a launch needs

The first three are in `shims/app/backboard/`.

| What | Without it | SkyRoom |
|---|---|---|
| `BKSDisplayServicesStart` | the app exits: "unable to communicate with backboardd" | interposed: `GSSetMainScreenInfo`, returns true |
| the notify state `com.apple.backboardd.backlight.changed` | reads 0, backlight off: on iOS 26.5 almost no animation is drawn | set to 100 |
| `com.apple.backboard.hid-services.xpc` | `BKSHIDEventDeliveryManager` asserts without an endpoint. `BKSHIDEventObserver` exits when the endpoint is invalid | an anonymous listener in the app that swallows everything |
| LaunchServices for `UTType` | a drag crashes in `-[UTType conformsToType:nil]`, a JPEG is no image and `UIImage` can't be read from an item provider | types from the runtime's and the app's declarations (`common/types.m`) |
| `com.apple.runningboard` | `acquireAssertion:` sleeps and tries again for 100 ms on the main thread | fails at once |

Missing without harm: logd, diagnosticd, iohideventsystem, fontservicesd, uiintelligencesupport, the shell endpoint (UIKit's
configuration falls back to defaults).

## Differences between runtimes

- iOS 18: `FBSWorkspace._queue` is a plain dispatch queue, later a `BSServiceDispatchQueue`. `FBSWorkspaceScenesClient` lacks some
  ivars. `BSServiceConnectionEndpoint` holds the XPC endpoint itself, later in a `BSXPCServiceConnectionEndpoint`.

## Not supported

- A second scene: `requestSceneWithOptions:` is answered with nil.
- Home Screen shortcuts as launch options.
- Occlusion, idle and backlight settings of a scene, which stay at their defaults.
