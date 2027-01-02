# Running the project's tests, and saving a flow as one

`skyroom test` runs XCTest, Swift Testing and UI tests without a booted simulator or a window:

```bash
skyroom build build-for-testing -scheme MyApp -destination 'generic/platform=iOS Simulator' ARCHS=arm64 -derivedDataPath build/DerivedData &&
  skyroom test -j 4 --clock jump build/DerivedData/Build/Products/*.xctestrun   # after a failed build it would run the old one
skyroom test --clock jump --only MyAppTests/LoginTests --only OtherTests/testOne build/DerivedData/Build/Products/*.xctestrun
```

- Only `build-for-testing` makes an `.xctestrun`. After another build, unit tests run from the app:
  `skyroom test …/MyApp.app/PlugIns/MyAppTests.xctest`.
- It exits 1 if a test fails or a name in `--only` has no test. For a failure it prints the failure's file and line, or what the app printed before a crash.
- `-v` also shows each step of a UI test and what passing tests and the app print and log, between the lines "Test Case … started"
  and "passed". With `--json` it goes to stderr. What the system's frameworks log is there only with `OS_ACTIVITY_DT_MODE=1`.
- Give your run its own profile (`-p`) when other agents may be running tests too.
- `-j 4` divides a target's tests among four processes. Leave it out when they share a server, a port or an account.
- `--clock jump` skips the time in which tests and app only wait. Use it for UI tests: about half of one is a second after each
  launch and the animation after each tap. While a web page is on the screen, time passes as usual. Leave it out for tests of an
  animation, a WebSocket, Network.framework or a script in a page that isn't on the screen: they may give up early.
- `waitForExistence` and other expectations look up to ten times a second, in Xcode once. A test that fails only here may have
  relied on that second: let it wait for what it uses next.
- `--list` lists the tests, `--json` prints a line for each result.
- `--attachments <folder>` keeps the screenshots and files the tests attach.
- `--sandbox` keeps the tests and the app out of the Mac's files, as with `skyroom run`. Use it for code you don't trust.
- UI tests can answer permission alerts, tap banners and use the Home Screen through `com.apple.springboard`, but not
  the apps of iOS. Key names on the on-screen keyboard are lowercase.
- On an iPhone Duo `XCUIDevice.shared.hinge?.angle = .pi` opens the phone and `0` closes it. In radians, it takes the nearest of 0°,
  130° and 180° and reads as that angle. Other devices have no `hinge`. SpringBoard is there only at 0°, and the phone can't be folded
  while the Home Screen or an alert of iOS is up.

## Which changed lines no test ran

Add `-enableCodeCoverage YES` to the build (the first time it compiles everything again) and `--coverage` to the tests, in the project's folder:

```
Tests ran 2 of the 6 changed lines of code, but not:
  Kit/Grade.swift:3  return "hard"
  Kit/Grade.swift:12-14  func level(_ ascent: Int) -> Int {
  Kit/Left.swift isn't in this build, or has no code
```

- It compares with the last commit. `--since origin/main` adds what the branch has committed.
- Lines that only a test of another target runs count as missed when `--only` leaves it out.
- It doesn't look into submodules. Without git it prints how many lines of each file ran. `--json` has it all in `summary.coverage`.

## Tests of a Swift package

```bash
cd Packages/MyKit   # xcodebuild -list names the schemes; the one for all targets usually ends in -Package
skyroom build build-for-testing -scheme MyKit-Package -destination 'platform=macOS' -derivedDataPath .build/xcode &&
  skyroom test --only ParserTests .build/xcode/Build/Products/*.xctestrun
```

- **While you edit tests** or a module that few others import, this takes about half the time of `swift test --filter`.
- **`swift test` is as good or better** after an edit of a module that most others import, and for a single run: the first
  build here compiles the whole package again into a folder of its own.

## Saving a flow as a test

Save it as a `.js` file in the repository and run it with `skyroom eval MyApp -f flows/sign-in.js`; it fails at the first
step that does. Start from a new profile, or write steps that work from any state.

```js
const step = async (name, f) => { const t = Date.now(); await f(); console.log(`ok  ${name} (${Date.now() - t} ms)`); };

await step('sign in', async () => {
  await app.getByTestId("email").fill("me@example.com");
  await app.getByRole("button", { name: "Sign In" }).tap();
  await expect(app.getByRole("heading", { name: "Inbox" })).toBeVisible({ timeout: 10000 });
});
```
