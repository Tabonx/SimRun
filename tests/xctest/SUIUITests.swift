import CoreLocation
import XCTest

final class ScreenshotTests: XCTestCase {
    @MainActor
    func testScreenOfTheRunnerAsItStarts() {
        XCTAssertGreaterThan(XCUIScreen.main.screenshot().image.size.height, 0)
    }
}

final class SlowKeyboardTests: XCTestCase {
    @MainActor
    private func tapTwoKeys(heldFor seconds: Int) {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.tabonx.skyroom.keyboardtest")
        app.launchArguments = ["-focus", "plain", "-hold", "\(seconds)"]
        app.launch()
        XCTAssertTrue(app.keys["q"].waitForExistence(timeout: 20))
        app.keys["q"].tap()
        app.keys["w"].tap()
        XCTAssertEqual(app.textFields["plain"].value as? String, "qw")
    }

    @MainActor
    func testTapWaitsForItsLetter() {
        tapTwoKeys(heldFor: 10)
    }

    @MainActor
    func testTapFailsWithoutItsLetter() {
        tapTwoKeys(heldFor: 1000)
    }
}

final class SUIUITests: XCTestCase {
    private var app: XCUIApplication!

    @MainActor
    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
    }

    @MainActor
    func testControlsAreThereOnceTheAppIs() {
        XCTAssertTrue(app.steppers.buttons["Increment"].exists)
    }

    @MainActor
    func testStepperCounts() {
        XCTAssertTrue(app.staticTexts["Count: 0"].waitForExistence(timeout: 10))
        app.steppers.buttons["Increment"].tap()
        app.steppers.buttons["Increment"].tap()
        XCTAssertTrue(app.staticTexts["Count: 2"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testTextFieldTakesText() throws {
        let field = app.textFields["Type here"]
        XCTAssertEqual(field.value as? String, "Type here")
        XCTAssertNil(try field.snapshot().value)
        field.tap()
        field.typeText("Žluťoučký kůň 1")
        XCTAssertEqual(field.value as? String, "Žluťoučký kůň 1")
        field.typeText(XCUIKeyboardKey.delete.rawValue + "2")
        XCTAssertEqual(field.value as? String, "Žluťoučký kůň 2")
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
    func testTerminatesAtOnce() {
        let start = Date()
        app.terminate()
        XCTAssertEqual(app.state, .notRunning)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    @MainActor
    func testTabsHaveTheirIdentifiers() {
        for _ in 0..<3 {
            app.launchArguments = ["-tabs"]
            app.launch()
            XCTAssertTrue(app.buttons["tab.two"].waitForExistence(timeout: 5))
        }
    }

    @MainActor
    func testWaitsNoLongerThanItMust() throws {
        app.launchArguments = ["-busy"]
        app.launch()
        var start = Date()
        XCTAssertTrue(app.buttons["Work"].waitForExistence(timeout: 5))
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.9)
        app.buttons["Work"].tap()
        XCTAssertTrue(app.staticTexts["done"].waitForExistence(timeout: 20))
        let found = Date().timeIntervalSince1970
        XCTAssertLessThan(found - (try XCTUnwrap(Double(app.staticTexts["done"].label))), 1.6)
        start = Date()
        XCTAssertFalse(app.buttons["Nobody"].waitForExistence(timeout: 2))
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 2)
    }

    func testFindsWhatComesShortlyBeforeTheTimeout() {
        for busy in [0, 0.5] {
            for seconds in 1 ... 5 {
                let start = Date()
                let late = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in Date().timeIntervalSince(start) > Double(seconds) - 0.1 }, object: nil)
                DispatchQueue.main.async {
                    Thread.sleep(forTimeInterval: busy)
                }
                XCTAssertEqual(XCTWaiter.wait(for: [late], timeout: Double(seconds) + 0.3), .completed, "after \(seconds) s, busy for \(busy) s")
            }
        }
    }

    @MainActor
    func testRowOpensAndGoesBack() {
        XCTAssertTrue(app.staticTexts["Row 3"].isHittable)
        XCTAssertFalse(app.debugDescription.contains("{inf"))   // the frame of an element without one is zero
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
    func testHinge() throws {
        let hinge = try XCTUnwrap(XCUIDevice.shared.hinge)
        let window = app.windows.firstMatch, springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func check(_ angle: CGFloat, _ width: CGFloat) {
            XCTAssertEqual(hinge.angle, angle, accuracy: 0.01)
            wait { window.frame.size.width == width }
            XCTAssertEqual(window.frame.origin, .zero)
            XCTAssertEqual(XCUIScreen.main.screenshot().image.size.width, width)
        }
        check(0, 466)
        _ = springboard.icons.firstMatch.exists
        hinge.angle = .pi
        check(.pi, 951)
        app.steppers.buttons["Increment"].tap()
        XCTAssertTrue(app.staticTexts["Count: 1"].waitForExistence(timeout: 5))
        hinge.angle = .pi / 2
        check(130 * .pi / 180, 951)
        XCUIDevice.shared.orientation = .landscapeLeft
        check(130 * .pi / 180, 669)
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        check(130 * .pi / 180, 951)
        hinge.angle = 0
        check(0, 466)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(springboard.icons["SUI"].waitForExistence(timeout: 20))
    }

    // An expected failure ends a test, so these three end with it.
    @MainActor
    func testHingeStaysBehindTheHomeScreen() throws {
        let hinge = try XCTUnwrap(XCUIDevice.shared.hinge)
        XCUIDevice.shared.press(.home)
        hinge.angle = 0
        XCTExpectFailure { hinge.angle = .pi } issueMatcher: { $0.compactDescription.contains("only while the app under test is in front") }
    }

    @MainActor
    func testSpringBoardIsThereOnlyOnTheCover() throws {
        let hinge = try XCTUnwrap(XCUIDevice.shared.hinge)
        hinge.angle = .pi
        addTeardownBlock { @MainActor in hinge.angle = 0 }
        let icon = XCUIApplication(bundleIdentifier: "com.apple.springboard").icons.firstMatch
        XCTExpectFailure { _ = icon.exists } issueMatcher: { $0.compactDescription.contains("set XCUIDevice.shared.hinge.angle to 0 first") }
    }

    @MainActor
    func testAppearance() {
        XCUIDevice.shared.appearance = .dark
        XCTAssertEqual(XCUIDevice.shared.appearance, .dark)
        wait { self.brightness() < 0.5 }
        app.launch()
        wait { self.brightness() < 0.5 }
        XCUIDevice.shared.appearance = .light
        wait { self.brightness() > 0.5 }
    }

    @MainActor
    private func wait(for condition: @escaping @MainActor () -> Bool) {
        expectation(for: NSPredicate { _, _ in MainActor.assumeIsolated { condition() } }, evaluatedWith: nil)
        waitForExpectations(timeout: 10)
    }

    @MainActor
    private func brightness() -> CGFloat {
        let picture = app.screenshot().image
        let average = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in
            picture.draw(in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.draw(average.cgImage!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return CGFloat(pixel[1]) / 255
    }

    @MainActor
    func testKeyboard() {
        XCTAssertFalse(app.keyboards.element.exists)
        let field = app.textFields["Type here"]
        field.tap()
        XCTAssertTrue(app.keys["T"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.keys["T"].isHittable)
        type("Teh", correctedTo: "The")
        wait { field.value as? String == "The " }
        XCUIDevice.shared.orientation = .landscapeLeft
        wait { self.app.keys["q"].exists && self.app.keys["q"].frame.height < self.app.keys["q"].frame.width }
        XCTAssertTrue(app.keys["q"].isHittable)
        type("world")
        wait { field.value as? String == "The world " }
        XCUIDevice.shared.orientation = .portrait
        wait { self.app.keys["h"].frame.height > self.app.keys["h"].frame.width }
        var typed = "The world "
        for letter in ["h", "i", "h", "i", "h", "i"] {
            app.keys[letter].tap()
            typed += letter
            XCTAssertEqual(field.value as? String, typed)
        }
        app.keyboards.buttons["Return"].tap()
        XCTAssertTrue(app.keyboards.element.waitForNonExistence(timeout: 10))
    }

    @MainActor
    private func type(_ word: String, correctedTo correction: String? = nil) {
        word.forEach { app.keys[String($0)].tap() }
        // the space takes only what is there, and on a busy Mac the keyboard's own process may start too late for this word
        for attempt in 1...3 {
            guard let correction, !app.descendants(matching: .any)[correction].firstMatch.waitForExistence(timeout: 5) else {
                break
            }
            print("again: no correction of \(word) within 5 s, try \(attempt)")
            word.forEach { _ in app.keys["delete"].tap() }
            word.forEach { app.keys[String($0)].tap() }
        }
        app.keys["space"].tap()
    }

    @MainActor
    func testLocation() {
        let systemTest = XCUIApplication(bundleIdentifier: "com.tabonx.skyroom.systemtest")
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: 50.0875, longitude: 14.4213))
        XCTAssertEqual(XCUIDevice.shared.location?.location.coordinate.latitude, 50.0875)
        systemTest.resetAuthorizationStatus(for: .location)
        systemTest.launchArguments = ["-show", "location"]
        systemTest.launch()
        systemTest.buttons["Allow location"].tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow While Using App"]
        XCTAssertTrue(allow.waitForExistence(timeout: 20))
        allow.tap()
        systemTest.buttons["Update location"].tap()
        systemTest.swipeUp()
        let place = systemTest.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'location 50.0875, 14.4213'"))
        XCTAssertTrue(place.firstMatch.waitForExistence(timeout: 20))
    }

    @MainActor
    func testWebContent() {
        let web = XCUIApplication(bundleIdentifier: "dev.cyan.webtest")
        web.launch()
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        XCTAssertTrue(web.webViews.staticTexts["WKWebView"].waitForExistence(timeout: 20))
        let field = web.webViews.textFields.firstMatch
        for _ in 0..<3 where !web.keyboards.element.exists {   // WebKit drops a tap on a page it hasn't drawn yet
            field.tap()
            _ = web.keyboards.element.waitForExistence(timeout: 5)
        }
        field.typeText("hello")
        XCTAssertEqual(field.value as? String, "hello")
    }

    @MainActor
    func testTextThatAPageAddsLater() {
        let web = XCUIApplication(bundleIdentifier: "dev.cyan.webtest")
        let page = "data:text/html,<body><script>setTimeout(()=>document.body.textContent='Late',2000)</script>"
        for arguments in [[page], [page, "-decoded"]] {
            web.launchArguments = arguments
            web.launch()
            XCTAssertTrue(web.webViews.staticTexts["Late"].waitForExistence(timeout: 10), "\(arguments)")
        }
    }

    @MainActor
    func testScreenshot() {
        let screenshot = app.screenshot()
        XCTAssertGreaterThan(screenshot.image.size.height, screenshot.image.size.width)
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "The app"
        attachment.lifetime = .keepAlways
        add(attachment)
        let title = app.staticTexts["SwiftUI (sim build)"]
        XCTAssertEqual(title.screenshot().image.size.width, title.frame.width, accuracy: 1)
        XCUIDevice.shared.orientation = .landscapeLeft
        wait { title.frame.width < 200 }
        XCTAssertEqual(title.screenshot().image.size.width, title.frame.width, accuracy: 1)
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    func testFails() {
        XCTAssertTrue(app.buttons["No such button"].exists)
    }
}

// What iOS shows around the app (docs/springboard.md).
final class SpringBoardTests: XCTestCase {
    private var app: XCUIApplication!
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    @MainActor
    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "com.tabonx.skyroom.around")
        app.resetAuthorizationStatus(for: .camera)
        app.resetAuthorizationStatus(for: .photos)
        app.launch()
    }

    @MainActor
    func testAlertAnsweredThroughSpringBoard() {
        app.buttons["camera"].tap()
        let alert = springboard.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.label.contains("Around"), alert.label)
        alert.buttons["Don’t Allow"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["camera false"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testHingeStaysWhileAnAlertIsUp() throws {
        let hinge = try XCTUnwrap(XCUIDevice.shared.hinge)
        app.buttons["camera"].tap()
        XCTAssertTrue(springboard.alerts.firstMatch.waitForExistence(timeout: 10))
        XCTExpectFailure { hinge.angle = .pi } issueMatcher: { $0.compactDescription.contains("without an alert of iOS over it") }
    }

    @MainActor
    func testHingeMovesAnAppThatWasBehindAnother() throws {
        let hinge = try XCTUnwrap(XCUIDevice.shared.hinge)
        XCTAssertFalse(springboard.alerts.firstMatch.exists)
        XCUIApplication(bundleIdentifier: "dev.cyan.sui").launch()
        hinge.angle = .pi
        app.activate()
        app.buttons["Taps: 0"].tap()
        XCTAssertTrue(app.buttons["Taps: 1"].waitForExistence(timeout: 5))
        hinge.angle = 0
        app.buttons["Taps: 1"].tap()
        XCTAssertTrue(app.buttons["Taps: 2"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testAlertAnsweredByAnInterruptionMonitor() {
        var interrupted = false
        let monitor = addUIInterruptionMonitor(withDescription: "photos") { alert in
            interrupted = true
            alert.buttons["Allow Full Access"].firstMatch.tap()
            return true
        }
        app.buttons["photos"].tap()
        sleep(1)
        app.buttons["Taps: 0"].tap()
        removeUIInterruptionMonitor(monitor)
        XCTAssertTrue(interrupted)
        XCTAssertTrue(app.staticTexts["photos 3"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testAlertOfTheAppInterrupts() {
        let monitor = addUIInterruptionMonitor(withDescription: "the app's own") { alert in
            alert.buttons["Fine"].tap()
            return true
        }
        app.buttons["alert"].tap()
        app.buttons["Taps: 0"].tap()
        removeUIInterruptionMonitor(monitor)
        XCTAssertTrue(app.buttons["Taps: 1"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["alert closed"].exists)
    }

    @MainActor
    func testBannerOpensTheApp() {
        app.buttons["notifications"].tap()
        let allow = springboard.buttons["Allow"]
        if allow.waitForExistence(timeout: 10) {
            allow.tap()
        }
        app.buttons["notify"].tap()
        let banner = springboard.descendants(matching: .any)["NotificationShortLookView"]
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        XCTAssertTrue(banner.label.contains("The cake is ready"), banner.label)
        banner.tap()
        XCTAssertTrue(app.staticTexts["response com.apple.UNNotificationDefaultActionIdentifier "].waitForExistence(timeout: 5))
    }

    @MainActor
    func testURLOpensTheApp() {
        app.buttons["Taps: 0"].tap()
        XCTAssertTrue(app.buttons["Taps: 1"].waitForExistence(timeout: 5))
        app.open(URL(string: "around://cake")!)
        XCTAssertTrue(app.staticTexts["url around://cake"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Taps: 0"].exists)
    }

    @MainActor
    func testLaunchedSpringBoardShowsTheHomeScreen() {
        springboard.launch()
        XCTAssertEqual(app.state, .runningBackground)
        XCTAssertTrue(springboard.icons["Around"].waitForExistence(timeout: 10))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
    }

    @MainActor
    func testIconOnTheHomeScreenOpensTheApp() {
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        let icon = springboard.icons["Around"]
        XCTAssertTrue(icon.waitForExistence(timeout: 10))
        XCTAssertTrue(springboard.icons["SUIUITests-Runner"].exists)
        icon.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
    }
}
