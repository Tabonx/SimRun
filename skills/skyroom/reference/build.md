# Building and reloading after an edit

```bash
skyroom build build -scheme MyApp -destination 'generic/platform=iOS Simulator' ARCHS=arm64 -derivedDataPath build/DerivedData
skyroom run --detach --headless --mute --clock jump --reload build/DerivedData/Build/Products/Debug-iphonesimulator/MyApp.app
skyroom reload MyApp         # after an edit
```

`skyroom reload MyApp` compiles the Swift files that changed and puts them into the running app in a second or two. The app
stays on its screen with its state. It needs a Debug build whose build directory is still there, and `run --reload` for
views that were added or removed.

- **Build with `skyroom build`** and `xcodebuild`'s arguments. The first build is `xcodebuild`'s, the next ones take a
  fraction of its time. Later `skyroom build` alone is enough, or with another action, `skyroom build
  build-for-testing`. It prints errors and warnings only.
- **Keep one `-derivedDataPath`** for the app and its tests. In another folder everything is built again.
- **`ARCHS=arm64`** is enough: SkyRoom needs Apple silicon and runs only the arm64 part of an app. Without it Xcode compiles
  everything for Intel Macs as well.
- **A change that can't be reloaded** (a stored property in a model, an asset, a string catalog) is then built, and the app
  starts again. The output says why. Go back to your screen in the app.
- **Status 1:** the code doesn't compile. **Status 8:** the change needs a build, and the app isn't from `skyroom build`.
- **Reloading doesn't replace the build.** `skyroom relaunch` starts the build, without what you have reloaded since. So run
  `skyroom build` before it, and with the tests before you call the change done.
- **A new file in a new folder** has to be named once: `skyroom reload MyApp Sources/New/View.swift Sources/Edited.swift`.
