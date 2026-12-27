# Running the project's tests, and saving a flow as one

`simrun test` runs XCTest, Swift Testing and UI tests without a booted simulator or a window:

```bash
simrun build build-for-testing -scheme MyApp -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DerivedData &&
  simrun test build/DerivedData/Build/Products/*.xctestrun   # after a failed build it would run the old one
simrun test --only MyAppTests/LoginTests --only OtherTests/testOne build/DerivedData/Build/Products/*.xctestrun
```

- Only `build-for-testing` makes an `.xctestrun`. After another build, unit tests run from the app:
  `simrun test …/MyApp.app/PlugIns/MyAppTests.xctest`.
- It exits 1 if a test fails, and prints the failure's file and line, or what the app printed before a crash.
- `-v` also shows what passing tests print, between the lines "Test Case … started" and "passed". It is long, so narrow it
  with `--only`. With `--json` it goes to stderr.
- Give your run its own profile (`-p`) when other agents may be running tests too.
- `-j 4` divides a target's tests among four processes. `--list` lists the tests, `--json` prints a line for each result.
- `--attachments <folder>` keeps the screenshots and files the tests attach.
- `--sandbox` keeps the tests and the app out of the Mac's files, as with `simrun run`. Use it for code you don't trust.
- UI tests can answer permission alerts, tap banners and use the Home Screen through `com.apple.springboard`, but not
  the apps of iOS. Key names on the on-screen keyboard are lowercase.

## Saving a flow as a test

Save it as a `.js` file in the repository and run it with `simrun eval MyApp -f flows/sign-in.js`; it fails at the first
step that does. Start from a new profile, or write steps that work from any state.

```js
const step = async (name, f) => { const t = Date.now(); await f(); console.log(`ok  ${name} (${Date.now() - t} ms)`); };

await step('sign in', async () => {
  await app.getByTestId("email").fill("me@example.com");
  await app.getByRole("button", { name: "Sign In" }).tap();
  await expect(app.getByRole("heading", { name: "Inbox" })).toBeVisible({ timeout: 10000 });
});
```
