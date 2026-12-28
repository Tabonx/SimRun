# Camera

Apps capture video, photos, codes, faces and movies from the Mac's camera, an image or a video file (`simrun help run`:
`--camera`). The Simulator has no camera: neither `cameracaptured` nor a sensor driver exists in the runtime, so `AVCaptureDevice`
finds none, whatever MobileGestalt says.

## How it works

- **The server** (`sim2host/camerahost.m`) renders each source into a ring of 12 IOSurfaces and sends their ports with a
  timestamp. Apps on the same Mac camera share one session, which runs only while an app's session does. A landscape camera is
  cropped to an upright 720×1280, so previews and Vision's coordinates match.
- **Two libraries.** `app.dylib` is also marked for watchOS, so it can't link AVFoundation. It has the client, the permission and
  MobileGestalt's answers, and loads `camera.dylib` once AVFCapture is loaded, which every UIKit process does at launch.
- **`camera.dylib`** makes its own subclasses of AVFoundation's devices, formats, inputs and photos, and replaces the methods of
  what the app makes: sessions, outputs, preview layers.
- The devices are a back and a front wide camera, with formats from 640×480 to 3840×2160. Focus, exposure and zoom keep their
  values and pulse the KVO that apps wait for. Setters ignore unsupported modes instead of throwing.
- An unrotated BGRA frame at 1× goes to the app without a copy.
- Codes and faces are found with Vision, about 10 times a second. Its barcode request falls back to revision 1 on the CPU in the
  Simulator. Its coordinates are from the bottom left, AVFoundation's from the top left.
- `UIImagePickerController` is replaced only for `.camera`.
- Sound comes from the app's microphone source ([microphone.md](microphone.md)).

## Permission

As for the microphone ([microphone.md](microphone.md#permission)): SimRun's on the Mac for a Mac camera, none for a file, and the
app's own. Without it `AVCaptureDeviceInput` fails with -11852 and a running stream is black. `SIMRUND_PERMISSIONS=camera:denied`
tests that.

## Not supported

- `AVCaptureMultiCamSession`, depth, ProRAW, Live Photos, Center Stage. They report that they are unsupported.
- Different pictures for front and back: both show the one source.
- `getUserMedia` in a web view, whose GPU process uses CMCapture directly.
- Another source while the app runs, and watchOS.
