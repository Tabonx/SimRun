# React Native, Expo and Flutter

`skyroom build` builds these apps too, from the workspace in `ios`. An edit of JavaScript or Dart needs no build and no
`skyroom reload`.

## React Native

```bash
npx react-native start --host 127.0.0.1 --no-interactive     # in the background, without CI in its environment
skyroom run --detach --headless --mute --clock jump --wait-for "Welcome" MyApp.app     # a text of its first screen
```

- **With `CI=1` Metro doesn't watch the files,** and edits never show. If your shell has it set, start Metro with `env -u CI`.
- **Wait for a text of the app** with `--wait-for` or `expect(…)`. `waitForIdle` can return while Metro still bundles.
- **An edit shows by itself** in a second or two. Check with `await expect(app.getByText("new text")).toBeVisible()`.

## Expo with a development client

```bash
npx expo start --dev-client --localhost --port 8081
skyroom run --detach --headless --mute --clock jump --wait-for "Welcome" \
  --open-url 'myscheme://expo-development-client/?url=http%3A%2F%2Flocalhost%3A8081' MyApp.app
skyroom eval MyApp --snapshot 'await app.getByTestId("xmark").tap()'
```

- **Metro runs here too:** the three points above hold.
- **Without the link** the app opens the launcher, which lists servers. The scheme is one of the app's `CFBundleURLSchemes`.
- **The developer menu** lies over the app after each launch. The last command closes it.

## Flutter

The build runs alone with the Dart code it was built with. To see edits, attach `flutter` in the project's folder:

```bash
url=$(skyroom logs MyApp -n 100000 | grep -o 'http://127.0.0.1:[0-9]*/[^ ]*' | tail -1)
flutter attach -d macos --debug-url "$url" --pid-file /tmp/my-flutter.pid > /tmp/my-flutter.log 2>&1 &
kill -USR2 $(cat /tmp/my-flutter.pid)     # once the file is there: restarts the app with the code of now
kill -USR1 $(cat /tmp/my-flutter.pid)     # after the next edits: hot reload, the app keeps its state
```

- **The first signal is `-USR2`.** A hot reload knows only the edits since `flutter` attached: with older ones the app stays as
  built, and the output says "Reloaded 0 libraries".
- **`-d macos`** although it is an iOS app. Without `-d`, `flutter` may choose an iPhone that is connected to the Mac.
- **Attach again after a relaunch:** the URL is new each time.
- **Dart's errors** are only in the output of `flutter attach`, those of the compiler and uncaught exceptions of the app.
- **The blinking cursor** of a focused text field never lets the app rest: `waitForIdle` returns false after 2 s. Use `expect(…)`, or
  set `EditableText.debugDeterministicCursor = true` in `main()`.
- **In a list with `reverse: true`** `scrollTo` and `scrollToEnd` stop short or don't find the row. `app.swipe(…)` works.

## All three

- **`--clock jump` doesn't skip the timers** of JavaScript and Dart: after `setTimeout` or `Future.delayed`, give `expect` a longer
  `timeout`.
