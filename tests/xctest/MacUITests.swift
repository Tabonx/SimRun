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
  func at(_ element: XCUIElement, _ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
    element.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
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
  func testMouseButtons() {
    open("Input")
    let canvas = input.images["Canvas"], report = input.staticTexts["Report"]
    canvas.doubleClick()
    XCTAssertEqual(did, "click 2")
    report.doubleClick()
    XCTAssertEqual(did, "opened")
    input.staticTexts["Line 1"].click()
    input.staticTexts["Line 3"].doubleClick()   // the click before is no part of it
    XCTAssertEqual(did, "opened line 3")
    canvas.rightClick()
    XCTAssertEqual(did, "right click")
    report.rightClick()
    XCTAssertFalse(app.menuItems["Lock"].isEnabled)
    app.menuItems["Move To"].click()
    app.menuItems["Trash"].click()
    XCTAssertEqual(did, "moved to the trash")
  }
  func testDrag() {
    open("Input")
    at(input.images["Canvas"], 20, 20).click(forDuration: 0.1, thenDragTo: at(input.images["Canvas"], 120, 30))
    XCTAssertEqual(did, "drag by 100, 10")
    open("Controls")
    let slider = app.windows["Controls"].sliders.firstMatch
    slider.adjust(toNormalizedSliderPosition: 0.8)
    XCTAssertEqual(slider.normalizedSliderPosition, 0.8, accuracy: 0.02)
  }
  func testDragAndDrop() {
    open("Lists")
    let lists = app.windows["Lists"]
    func text(_ name: String) -> String { lists.staticTexts[name].value as? String ?? "" }
    at(lists.staticTexts["One"], 5, 5).click(forDuration: 0.1, thenDragTo: at(lists.staticTexts["Three"], 5, 14))
    XCTAssertEqual(text("order"), "Two Three One Four")
    lists.staticTexts["Parcel"].click(forDuration: 0.1, thenDragTo: lists.staticTexts["Shelf"])
    XCTAssertEqual(text("lists.did"), "parcel 16 inside")
    XCUIElement.perform(withKeyModifiers: .option) {
      lists.staticTexts["Parcel"].click(forDuration: 0.1, thenDragTo: lists.staticTexts["Shelf"])
    }
    XCTAssertEqual(text("lists.did"), "parcel 1 inside")
    lists.staticTexts["Parcel"].click(forDuration: 0.1, thenDragTo: lists.staticTexts["Files only"])
    XCTAssertEqual(text("lists.did"), "parcel 0 inside")
    lists.staticTexts["Parcel"].click(forDuration: 0.1, thenDragTo: lists.staticTexts["Asks"])
    app.buttons["Replace"].click()
    XCTAssertEqual(text("lists.did"), "parcel 16 inside")
  }
  func testMovesAndResizesAWindow() {
    open("Input")
    let before = input.frame, corner = CGPoint(x: before.width - 1, y: before.height - 1)
    func drag(_ from: CGPoint, by distance: CGFloat) { at(input, from.x, from.y).click(forDuration: 0.1, thenDragTo: at(input, from.x + distance, from.y)) }
    drag(CGPoint(x: 300, y: 12), by: 50)
    XCTAssertEqual(input.frame, before.offsetBy(dx: 50, dy: 0))
    drag(CGPoint(x: 300, y: 12), by: -50)
    drag(corner, by: 40)
    let grown = input.frame.width - before.width
    XCTAssertGreaterThan(grown, 0)
    drag(CGPoint(x: corner.x + grown, y: corner.y), by: -40)
    XCTAssertEqual(input.frame, before)   // macOS keeps it for the next test
  }
  func testHover() {
    open("Input")
    input.images["Canvas"].hover()
    XCTAssertEqual(did, "entered")
    input.buttons["Open"].hover()
    XCTAssertEqual(did, "left")
    input.staticTexts["Report"].hover()
    XCTAssertEqual(did, "over the report")
    input.buttons["Open"].hover()
    XCTAssertEqual(did, "off the report")
  }
  func testScroll() {
    open("Input")
    input.images["Canvas"].scroll(byDeltaX: 5, deltaY: -30)
    XCTAssertEqual(did, "scrolled by 5, -30")
    input.images["Canvas"].swipeUp()
    XCTAssertTrue(did.hasSuffix(" and ended"), did)
    XCTAssertTrue(input.staticTexts["Line 1"].isHittable)
    input.outlines.firstMatch.swipeUp()
    XCTAssertFalse(input.staticTexts["Line 1"].isHittable)
    open("Controls")
    app.windows["Controls"].buttons["Offer 5"].click()   // scrolled to first
    open("Input")
    XCTAssertEqual(did, "offer 5")
  }
  func testPictures() throws {
    open("Input")
    let canvas = input.images["Canvas"], frame = canvas.frame, scale = NSScreen.screens[0].backingScaleFactor
    func check(_ shot: XCUIScreenshot, of place: CGRect, line: UInt = #line) throws {   // the canvas is there, and nothing of it over its edge
      let pixels = try XCTUnwrap(NSBitmapImageRep(data: shot.pngRepresentation), line: line)
      XCTAssertEqual(CGSize(width: pixels.pixelsWide, height: pixels.pixelsHigh), CGSize(width: place.width * scale, height: place.height * scale), line: line)
      for (y, isGreen) in [(frame.minY - 2, false), (frame.minY + 2, true), (frame.maxY - 2, true), (frame.maxY + 2, false)] where y > place.minY && y < place.maxY {
        let color = try XCTUnwrap(pixels.colorAt(x: Int((frame.midX - place.minX) * scale), y: Int((y - place.minY) * scale)), line: line)
        XCTAssertEqual(color.greenComponent - color.redComponent > 0.3, isGreen, "\(y): \(color)", line: line)
      }
    }
    try check(canvas.screenshot(), of: frame)
    try check(input.screenshot(), of: input.frame)
    try check(XCUIScreen.main.screenshot(), of: NSScreen.screens[0].frame)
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
  func testMenuFilledAsItOpens() {
    app.launchEnvironment = ["MACTEST_MENU": "1"]
    app.launch()
    open("Input")
    app.menuBars.menuBarItems["Filled"].click()
    app.menuBars.menuItems["Counting"].click()
    app.menuBars.menuItems["Counted 1"].click()
    XCTAssertEqual(did, "chose Counted 1")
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
  func testWaitsNoLongerThanItMust() {
    let window = app.windows["MacTest"]
    var start = Date()
    XCTAssertTrue(window.waitForExistence(timeout: 5))
    XCTAssertLessThan(Date().timeIntervalSince(start), 0.9)
    start = Date()
    XCTAssertFalse(window.buttons["Nobody"].waitForExistence(timeout: 2))
    XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 2)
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
    window.staticTexts["In a card"].click()
    XCTAssertEqual(window.staticTexts["covered.did"].value as? String, "card")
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
  func testDropOutsideOfTheApp() {
    app.menuBars.menuBarItems["Window"].click()
    app.menuBars.menuItems["Lists"].click()
    let parcel = app.windows["Lists"].staticTexts["Parcel"].coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 5, dy: 5))
    parcel.click(forDuration: 0.1, thenDragTo: parcel.withOffset(CGVector(dx: -2000, dy: 0)))
  }
  func testScrollWithAMenuOpen() {
    app.menuBars.menuBarItems["File"].click()
    field.scroll(byDeltaX: 0, deltaY: 10)
  }
  func testHoverWithAMenuOpen() {
    app.menuBars.menuBarItems["File"].click()
    field.hover()
  }
  func testSecondDisplay() throws {
    let second = try XCTUnwrap(XCUIScreen.screens.dropFirst().first, "takes pictures only of the first display: there is no other")
    _ = second.screenshot()
  }
  func testMinimize() { app.windows["MacTest"].buttons[XCUIIdentifierMinimizeWindow].click() }
  func testArgumentTakenForAFile() {
    app.terminate()
    app.launchArguments = ["--sample", "-currency", "CZK"]
    app.launch()
    field.click()
  }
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
