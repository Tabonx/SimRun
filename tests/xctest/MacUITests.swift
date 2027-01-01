import XCTest

// What `skyroom test` does in the macOS app, MacTest: its windows say what came of a click or a key (tests/apps/mactest/Input.swift).
final class MacUITests: XCTestCase {
  let app = XCUIApplication()
  var input: XCUIElement { app.windows["Input"] }
  var did: String { input.staticTexts["did"].value as? String ?? "" }

  override func setUp() {
    continueAfterFailure = false
    app.launch()
  }
  func open(_ window: String) {
    app.menuBars.menuBarItems["Window"].click()
    app.menuBars.menuItems[window].click()
    XCTAssertTrue(app.windows[window].waitForExistence(timeout: 5))
  }
  func testWindowsAndApps() {
    XCTAssertEqual(app.state, .runningForeground)
    XCTAssertEqual(app.windows.count, 1)
    XCTAssertEqual(app.windows["MacTest"].textFields.count, 1)
    XCTAssertTrue(app.windows["MacTest"].debugDescription.contains("TextField"))
    app.activate()
    let same = XCUIApplication(bundleIdentifier: "com.example.skyroom.mactest")
    XCTAssertTrue(same.windows["MacTest"].exists)
    app.terminate()
    XCTAssertEqual(app.state, .notRunning)
    app.launchArguments = ["-note", "from the test"]
    app.launch()
    XCTAssertEqual(app.windows["MacTest"].textFields.firstMatch.value as? String, "from the test")
  }
  func testText() {
    open("Input")
    let field = input.textFields.firstMatch
    field.click()
    field.typeText("Hi, Žofie 👩‍👧!")
    XCTAssertEqual(field.value as? String, "Hi, Žofie 👩‍👧!")
    field.typeKey("a", modifierFlags: .command)
    field.typeText("New")
    field.typeKey(.delete, modifierFlags: [])
    field.typeKey(.leftArrow, modifierFlags: .shift)
    field.typeText("o")
    XCTAssertEqual(field.value as? String, "No")
    app.typeKey("2", modifierFlags: [.command, .shift])
    XCTAssertEqual(did, "shifted")
    app.typeKey("5", modifierFlags: .control)
    XCTAssertEqual(did, "held true")
  }
  func testClicks() {
    open("Input")
    input.buttons["Press"].click()
    XCTAssertEqual(did, "pressed")
    let canvas = input.images["Canvas"]
    canvas.click()
    XCTAssertEqual(did, "click")
    XCUIElement.perform(withKeyModifiers: [.command, .option]) { canvas.click() }
    XCTAssertEqual(did, "command option click")
    XCUIElement.perform(withKeyModifiers: .command) {
      XCUIElement.perform(withKeyModifiers: .shift) { canvas.click() }
      XCTAssertEqual(did, "shift command click")
      canvas.click()
      XCTAssertEqual(did, "command click")
    }
    canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.1)).click()
    XCTAssertEqual(did, "click")
  }
  func testMenus() {
    open("Input")
    app.menuBars.menuBarItems["Keys"].click()
    app.menuBars.menuItems["Sort"].click()
    app.menuBars.menuItems["By Name"].click()
    XCTAssertEqual(did, "sorted by name")
    app.menuBars.menuBarItems["Keys"].click()
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertEqual(did, "sorted by name")
    app.menuBars.menuBarItems["Keys"].click()
    XCTAssertFalse(app.menuBars.menuItems["Never"].isEnabled)
    app.menuBars.menuItems["Key z"].click()
    XCTAssertEqual(did, "key z")
  }
  func testAlternateItems() {
    app.terminate()
    app.launchEnvironment = ["MACTEST_MENU": "1"]
    XCUIElement.perform(withKeyModifiers: .option) {
      app.launch()
      app.menuBars.menuBarItems["AppKit"].click()
      XCTAssertTrue(app.menuBars.menuItems["Alternate"].isHittable)
      XCTAssertTrue(app.menuBars.menuItems["Group"].isHittable)
      app.menuBars.menuItems["Alternate"].click()
    }
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
  }
  func testMenuButtonAndDialog() {
    open("Input")
    input.menuButtons["Export"].click()
    input.menuButtons["Export"].menuItems["PNG"].click()
    XCTAssertEqual(did, "exported a PNG")
    app.menuBars.menuBarItems["Keys"].click()
    app.menuBars.menuItems["Ask"].click()
    XCTAssertTrue(app.dialogs.buttons["Yes"].waitForExistence(timeout: 5))
    app.dialogs.buttons["Yes"].click()
    XCTAssertEqual(did, "yes")
  }
  func testQuits() {
    app.menuBars.menuBarItems["MacTest"].click()
    app.menuBars.menuItems["Quit MacTest"].click()
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
    app.launch()
    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
  }
  func testPopUpButton() {
    open("Controls")
    let flavor = app.windows["Controls"].popUpButtons.firstMatch
    XCTAssertEqual(flavor.value as? String, "Plum")
    flavor.click()
    flavor.menuItems["Fig"].click()
    XCTAssertEqual(flavor.value as? String, "Fig")
  }
  func testSheetAndAlert() {
    open("Controls")
    let window = app.windows["Controls"]
    window.buttons["Sheet"].click()
    XCTAssertTrue(app.sheets.buttons["Done"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.sheets.buttons["Done"].isHittable)
    app.sheets.buttons["Done"].click()
    XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5))
    window.buttons["Alert"].click()
    XCTAssertTrue(app.sheets.buttons["Cancel"].waitForExistence(timeout: 5))
    app.sheets.buttons["Cancel"].click()
    XCTAssertTrue(app.sheets.firstMatch.waitForNonExistence(timeout: 5))
  }
  func testWindowWithAWebPage() {
    app.terminate()
    app.launchEnvironment = ["MACTEST_WEB": "1"]
    app.launch()
    sleep(1)   // the page is there only then
    XCTAssertTrue(app.windows["Web"].debugDescription.contains("a web page, which"))
    open("Input")
  }
  func testWhatIsCovered() {
    open("Covered")
    let window = app.windows["Covered"], below = window.buttons["Below"]
    XCTAssertTrue(below.isHittable)
    window.checkBoxes["Cover"].click()
    below.click()
    XCTAssertEqual(window.staticTexts["covered.did"].value as? String, "nothing")
    window.checkBoxes["Cover"].click()
    below.click()
    XCTAssertEqual(window.staticTexts["covered.did"].value as? String, "below")
    open("Input")
    XCTAssertFalse(below.isHittable)
  }
}

// Each fails, and says what of it there isn't.
final class NotSupportedTests: XCTestCase {
  let app = XCUIApplication()
  override func setUp() {
    continueAfterFailure = false
    app.launch()
  }
  var field: XCUIElement { app.windows["MacTest"].textFields.firstMatch }
  func testRightClick() { field.rightClick() }
  func testDoubleClick() { field.doubleClick() }
  func testDrag() { field.click(forDuration: 0.1, thenDragTo: app.windows["MacTest"]) }
  func testScroll() { field.scroll(byDeltaX: 0, deltaY: 10) }
  func testHover() { field.hover() }
  func testScreenshot() { _ = app.screenshot() }
  func testKeyThatIsMissing() { field.typeKey(.F13, modifierFlags: []) }
  func testShortcutWithoutAKey() { field.typeKey("é", modifierFlags: .command) }
  func testAlternateItem() {
    app.menuBars.menuBarItems["File"].click()
    app.menuBars.menuItems["Close All"].click()
  }
  func testItemOfADisabledMenu() {
    app.terminate()
    app.launchEnvironment = ["MACTEST_MENU": "1"]
    app.launch()
    app.menuBars.menuBarItems["AppKit"].click()
    app.menuBars.menuItems["By Kind"].click()
  }
  func testStatusItem() { app.statusItems["Mail"].click() }
  func testSecondApp() { XCUIApplication(url: URL(fileURLWithPath: "/System/Applications/Calculator.app")).launch() }
}
