import XCTest

final class SUIUITests: XCTestCase {
    private var app: XCUIApplication!

    @MainActor
    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
    }

    @MainActor
    func testStepperCounts() {
        XCTAssertTrue(app.staticTexts["Count: 0"].waitForExistence(timeout: 10))
        app.steppers.buttons["Increment"].tap()
        app.steppers.buttons["Increment"].tap()
        XCTAssertTrue(app.staticTexts["Count: 2"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testTextFieldTakesText() {
        let field = app.textFields["Type here"]
        field.tap()
        field.typeText("Žluťoučký kůň 1")
        XCTAssertEqual(field.value as? String, "Žluťoučký kůň 1")
    }

    @MainActor
    func testToggleSwitches() {
        let toggle = app.switches["A toggle"]
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.switches.firstMatch.tap()
        expectation(for: NSPredicate(format: "value == '0'"), evaluatedWith: toggle)
        waitForExpectations(timeout: 5)
    }

    @MainActor
    func testRowOpensAndGoesBack() {
        XCTAssertTrue(app.staticTexts["Row 3"].isHittable)
        app.buttons["Row 3"].tap()
        XCTAssertTrue(app.staticTexts["Detail 3"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Row 3"].isHittable)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["Row 3"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testSwipeFromTheEdgeGoesBack() {
        app.buttons["Row 3"].tap()
        XCTAssertTrue(app.staticTexts["Detail 3"].waitForExistence(timeout: 5))
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertTrue(app.buttons["Row 3"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testBackgroundAndBack() {
        app.steppers.buttons["Increment"].tap()
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(app.staticTexts["Count: 1"].exists)
        app.terminate()
        XCTAssertEqual(app.state, .notRunning)
    }

    @MainActor
    func testRotation() {
        XCUIDevice.shared.orientation = .landscapeLeft
        let window = app.windows.firstMatch
        expectation(for: NSPredicate { _, _ in window.frame.width > window.frame.height }, evaluatedWith: nil)
        waitForExpectations(timeout: 10)
        XCTAssertEqual(window.frame.origin, .zero)
        app.steppers.buttons["Increment"].tap()
        XCTAssertTrue(app.staticTexts["Count: 1"].waitForExistence(timeout: 5))
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    func testScreenshot() {
        let size = app.screenshot().image.size
        XCTAssertGreaterThan(size.height, size.width)
    }

    @MainActor
    func testFails() {
        XCTAssertTrue(app.buttons["No such button"].exists)
    }
}
