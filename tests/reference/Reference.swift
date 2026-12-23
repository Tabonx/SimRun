import XCTest

// What the real Simulator says about an app: runs the steps in AXREF_STEPS (one a line) through XCUITest and prints
// the accessibility tree XCUITest sees. axref.sh builds and runs it.
//   tap <identifier or label>, at <x> <y>, press <…> (a long press), swipe up, type <text>,
//   sleep <seconds>, dump <title>
final class Reference: XCTestCase {
  @MainActor func testSteps() throws {
    continueAfterFailure = true
    let env = ProcessInfo.processInfo.environment
    let app = XCUIApplication(bundleIdentifier: env["AXREF_APP"]!)
    app.launchArguments = (env["AXREF_ARGS"] ?? "").split(separator: " ").map(String.init)
    app.launch()
    for step in env["AXREF_STEPS"]!.split(separator: "\n") {
      let verb = step.prefix { $0 != " " }, argument = step.dropFirst(verb.count + 1)
      let named = NSPredicate(format: "identifier == %@ OR label == %@", String(argument), String(argument))
      let element = app.descendants(matching: .any).matching(named).firstMatch
      switch verb {
      case "tap":
        print("AXREF tap \(argument): \(element.waitForExistence(timeout: 20)) hittable \(element.isHittable) frame \(element.frame)")
        element.tap()
      case "at":
        let xy = argument.split(separator: " ").map { Double($0)! }
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: xy[0], dy: xy[1])).tap()
      case "press":
        element.press(forDuration: 1)
      case "swipe":
        app.swipeUp()
      case "type":
        app.typeText(String(argument))
      case "sleep":
        Thread.sleep(forTimeInterval: Double(argument)!)
      case "dump":
        Thread.sleep(forTimeInterval: 1)
        print("AXREF === \(argument)\n\(app.debugDescription)\nAXREF end")
      default:
        XCTFail("unknown step \(step)")
      }
    }
  }
}
