# The render server and the display

The app runs QuartzCore's render server (`CAWindowServer`) in its own process. Its display is a fake `SimFramebuffer`, and the GPU
work happens in SkyRoom:

```
app: CAWindowServer ─▶ SimFramebuffer (simfb.m) ─▶ frames as IOSurfaces ─▶ the window
     Metal, IOSurface ── sim2host XPC ─▶ SkyRoom: MTLSimImplementation, IOSurfaceRemoteServer (gpuhost.m)
     shader compiles ── XPC ─▶ MTLCompilerService, a Simulator process that xpcservices.dylib starts
```

## Starting the server

The render module does what backboardd does, before UIKit asks for displays: `[CAWindowServer serverWithOptions:@{}]`. In
QuartzCore that

1. starts the render server's thread (`CA::Render::Server::start`),
2. asks SimFramebuffer for its displays (`_detectSimDisplays`) and makes a `SimServer` with a thread and a render timer for each,
3. checks in `com.apple.CARenderServer`, where clients (`+[CAContext remoteContextWithOptions:]`) find it.

The module then shows the scene's layers with a `CALayerHost` in a displayable context, scaled by the display's scale, as the
server draws in pixels.

- The main display is the first whose **name starts with "LCD"**. A display without a `kCADisplayDeviceName` is dropped, one
  without a name too.
- The mode needs color space 1 and a refresh rate, or CoreAnimation maps no surfaces. The size is that of the device type
  (`SIMULATOR_MAINSCREEN_*`).
- An iPhone Duo has two, each with a thread and frames of its own. The host is shown only those of the display in use
  (`SkyRoomFBUseInner`).
- The Mac's WindowServer has a `com.apple.CARenderServer` too. It gives a Simulator process a context, but draws nothing of what
  that commits.

## SimFramebuffer

QuartzCore loads `$SIMULATOR_FRAMEBUFFER_FRAMEWORK` and **looks up all 58 symbols, aborting if one is missing**. It calls about
21. Their signatures are in `simfb.m`.

- The objects only have to survive `CFRetain` and `CFArray`, so NSObjects do.
- A frame is `SwapBegin`, `SwapAddSurface` with the dirty rect, `SwapSetCallback`, `SwapSubmit`. The callback must fire exactly
  once per swap: CoreAnimation frees its context there.
- There is no vsync: the server drives itself from the mode's refresh rate, and the callback comes at once.
- CoreAnimation cycles three framebuffers and **doesn't wait for the callback** before it draws into one again, as little as 22 ms
  after it was presented. Shown as they are, they tear whenever the window is more than two frames behind.
- So each frame is copied on the GPU into one of up to four display buffers. The host acknowledges a frame two refresh intervals
  after showing it, and a buffer is written again only once it is older than that, or after 250 ms. Without a free buffer the
  frame is dropped.
- Outside the rect CoreAnimation presents, a framebuffer can hold an older frame. So SimFramebuffer keeps the screen's picture in
  a surface of its own and copies from that.
- In landscape the display stays portrait. SimFramebuffer turns each frame as it copies it
  ([fidelity.md](fidelity.md#orientation)).

`SIMFB_CHECK=1` reports stale pixels and buffers overwritten while on screen.

## The host services

CoreAnimation has no software renderer in the Simulator, so it needs Metal. Sim Metal and sim IOSurface are clients of services on
the Mac:

- `com.apple.IOSurface.Remote`: `-[IOSurfaceRemoteServer initWithListener:options:]` of the Mac's IOSurface.framework.
- `com.apple.metal.simulator`: `init_with_xpc_connection` of MTLSimImplementation.framework, which installs the handlers itself.

**The wire format.** libxpc stamps each message with a magic: `?cpx` is native to the Simulator, `!CPX` is sim2host. A listener on
the Mac accepts such peers only if **the listener itself** had `xpc_connection_enable_sim2host_4sim` before activation. Otherwise
the client sees "Connection interrupted". `xpc_endpoint_copy_listener_port_4sim` gives the port to register in simns, and
`xpc_endpoint_create_mach_port_4sim` turns it back into an endpoint.

`IOSURFACE_REMOTE_EMULATED=1` makes surfaces in the process, which the Mac's Metal can't use.

A shared `MTLHeap` makes the Mac's Metal assert in SkyRoom, which takes every app down.

## The shader compiler

`com.apple.MTLCompilerService` is an XPC service in Metal.framework that launchd_sim would start. Without it the first draw aborts
in `create_fragment_shader`. `xpcservices.dylib` starts it on the first connection. In the child, its `xpc_main` turns the
service's handler into an anonymous listener and sends the port back.

- **One request at a time.** launchd_sim starts a compiler per connection (`_MultipleInstances`), because the service can't bear
  two in one process: that of iOS 26.5 crashes in LLVM, at a different place each time. SkyRoom's single process puts all peers on
  one serial queue.
- **It is started again** after it dies, on the next connection.
- **Shaders are kept once for the Mac**, in `~/Library/Caches/com.tabonx.skyroom/Shaders/<runtime build>`
  (`MTLSetShaderCachePath`). Metal would keep them in each app's container, and compiling UIKit's takes 0.3 s of CPU time. A
  folder over 500 MB starts afresh. A confined app has its own cache, as others would run what it writes.
- A launch with a warm cache never connects to the compiler, which hides its problems. Remove the folder to test a change here.

## Frames nobody watches

A frame costs SkyRoom 3.5 ms of CPU time, for some 105 render passes with Liquid Glass. A headless app that nobody watches is
therefore drawn at most 20 times a second.

- CoreAnimation draws in a block that its timer puts on the display thread's run loop. `pace.m` interposes `CFRunLoopPerformBlock`
  and holds the block until 50 ms after the last frame. The first frame after a still screen isn't held. Animations and display
  links keep their time.
- The host's answer to a frame says whether someone watches: a window or a film. Before a film the host also says it
  at once (`SR_MSG_WATCHED`), as a clock that jumps would be far into it by then. A screenshot within 60 ms of the last frame waits that
  time out.
- On a clock that jumps the 50 ms are the app's. While the clock is manual or has a speed, every frame is drawn.

## Memory of a still screen

A surface of an iPhone 18 Pro takes 12 MB, and a drawing app has seven. Display buffers not used for a second go. After two still
seconds the framebuffers and the picture are emptied (`kIOSurfacePurgeableEmpty`). They stay valid and get memory again when drawn
into.

- CoreAnimation expects the rest of each framebuffer to be as it was. `setGrayscale:` with the value the display has marks all of
  all three as dirty and draws one.
- The next frame is a whole one. It is also copied to the framebuffer that redraw went to, because two frames later CoreAnimation
  draws only the changes there.
- The GPU driver holds a surface's memory for up to a second after its last use, so that framebuffer is emptied 1.5 s later.

A blinking caret would keep the screen from ever being still, so it doesn't blink in a headless app (`textinput.m`).

The `still` check compares the pictures before, during and after.

## Not supported

Changes of the display while an app runs, external displays, HDR, brightness and backlight.
