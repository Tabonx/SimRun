import os
import Testing
#if os(macOS)
import AppKit
#else
import UIKit
import WebKit
#endif
import XCTest

final class LegacyTests: XCTestCase {
    func testPasses() {
        print("printed by a test that passes")
    }

    func testFails() {
        XCTAssertEqual(1 + 1, 3, "sum")
    }

    func testThrows() throws {
        throw CocoaError(.fileNoSuchFile)
    }

    func testSkips() throws {
        throw XCTSkip("not today")
    }

    func testExpectedFailure() {
        XCTExpectFailure("known") {
            XCTFail("known failure")
        }
    }

    func testAwaits() async throws {
        if ProcessInfo.processInfo.environment["STDERR_ELSEWHERE"] != nil {
            dup2(open("/dev/null", O_WRONLY), STDERR_FILENO)
        }
        try await Task.sleep(for: .seconds(ProcessInfo.processInfo.environment["NAP"].flatMap(Double.init) ?? 0.01))
    }

    @MainActor
    func testWindowOfTheHost() throws {
        try XCTSkipIf(!["dev.cyan.sui", "com.example.skyroom.mactest"].contains(Bundle.main.bundleIdentifier), "no host")
        #if os(macOS)
        let windows = NSApplication.shared.windows
        #else
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        #endif
        XCTAssertFalse(windows.isEmpty)
    }

    @MainActor
    func testTextThatAPageAddsLater() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["PAGE"] == nil, "for a clock that jumps")
        #if !os(macOS)
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        let web = WKWebView(frame: window.bounds)
        window.addSubview(web)
        window.isHidden = false
        web.loadHTMLString("<script>setTimeout(() => document.title = 'Late', 2000)</script>", baseURL: nil)
        let late = XCTNSPredicateExpectation(predicate: NSPredicate(format: "title == 'Late'"), object: web)
        XCTAssertEqual(XCTWaiter.wait(for: [late], timeout: 10), .completed)
        #endif
    }
}

#if os(macOS)
final class MacTests: XCTestCase {
    @MainActor
    func testShowsAWindow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        XCTAssertTrue(window.isVisible)
        RunLoop.main.run(until: .now + 1)
        window.close()
    }

    func testHasItsOwnData() {
        XCTAssertEqual(NSHomeDirectory(), ProcessInfo.processInfo.environment["HOME"])
        print("home: \(NSHomeDirectory()), bundle: \(Bundle(for: MacTests.self).bundlePath)")
    }

    func testAttaches() {
        let attachment = XCTAttachment(string: "attached")
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

@Suite struct ExitTests {
    @Test func exits() async {
        await #expect(processExitsWith: .exitCode(3)) {
            exit(3)
        }
    }

    @Test func crashes() async {
        await #expect(processExitsWith: .failure) {
            fatalError("crash on purpose")
        }
    }

    @Test func exitsOtherwise() async {
        await #expect(processExitsWith: .exitCode(3)) {
            exit(4)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANG"] != nil)) func hangs() async {
        await #expect(processExitsWith: .success) {
            try await Task.sleep(for: .seconds(1000))
        }
    }

    @Test func hasTheEntitlementsAndTheKeychain() async throws {
        @Sendable func state() -> String {
            let groups = SecTaskCopyValueForEntitlement(SecTaskCreateFromSelf(nil)!, "keychain-access-groups" as CFString, nil)
            let item = [kSecClass: kSecClassGenericPassword, kSecAttrAccount: "exit test", kSecUseDataProtectionKeychain: true] as [CFString: Any]
            return "groups: \(groups as? [String] ?? []), item: \(SecItemCopyMatching(item as CFDictionary, nil))"
        }
        SecItemAdd([kSecClass: kSecClassGenericPassword, kSecAttrAccount: "exit test", kSecUseDataProtectionKeychain: true] as [CFString: Any] as CFDictionary, nil)
        let result = try await #require(processExitsWith: .success, observing: [\.standardOutputContent]) {
            print(state())
        }
        #expect(String(decoding: result.standardOutputContent, as: UTF8.self).contains(state()))
        #expect(state().hasSuffix("item: 0"))
    }

    @Test func staysHiddenWithTheDataOfItsProfile() async throws {
        let home = NSHomeDirectory()
        let result = try await #require(processExitsWith: .success, observing: [\.standardOutputContent]) {
            await MainActor.run {
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: .titled, backing: .buffered, defer: false)
                window.orderFrontRegardless()
                RunLoop.main.run(until: .now + 1)
                print("home: \(NSHomeDirectory()), window: \(window.isVisible)")
            }
        }
        #expect(String(decoding: result.standardOutputContent, as: UTF8.self).contains("home: \(home), window: true"))
    }
}
#endif

final class XCTestRunTests: XCTestCase {
    func testTakesItsArgumentsAndEnvironment() throws {
        let fruit = try XCTUnwrap(ProcessInfo.processInfo.environment["FRUIT"])
        XCTAssertEqual(fruit, "pear")
        XCTAssertEqual(UserDefaults.standard.string(forKey: "Fruit"), "apple")
    }
}

final class DeadlyTests: XCTestCase {
    func test1Crashes() {
        print("about to crash")
        if ProcessInfo.processInfo.environment["CRASH_LATE"] != nil {
            sleep(3)
        }
        fatalError("crash on purpose")
    }

    func test2Hangs() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["HANG"] == nil, "HANG is not set")
        while true {
            sleep(1)
        }
    }

    func test3RunsAfterACrash() {}
}

final class ConfinedTests: XCTestCase {
    func testCannotReadTheMac() throws {
        guard let secret = ProcessInfo.processInfo.environment["SECRET"] else {
            throw XCTSkip("SECRET is not set")
        }
        XCTAssertThrowsError(try String(contentsOfFile: secret, encoding: .utf8))
    }
}

final class StoppedTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func test1StopsAtItsFirstFailure() {
        XCTFail("first")
        XCTFail("second")
    }

    func test2RunsAfterwards() {}
}

@Suite struct ModernTests {
    @Test func passes() {
        print("printed by one of Swift Testing")
        Logger(subsystem: "com.example.tests", category: "words").notice("logged by one of Swift Testing")
        #expect(1 + 1 == 2)
    }

    @Test func fails() {
        #expect(1 + 1 == 3)
    }

    @Test(.disabled("not today")) func skips() {}

    @Test("Takes a number", arguments: [1, 2, 3]) func takes(number: Int) {
        #expect(number != 2)
    }

    @Test(.serialized, arguments: [1, 2, 3]) func takesInOrder(number: Int) {
        #expect(number != 2)
    }

    @Test func knownIssue() {
        withKnownIssue {
            Issue.record("known")
        }
    }
}

private let together = ProcessInfo.processInfo.environment["CRASH_TOGETHER"]
@Suite struct TogetherTests {
    @Test(.enabled(if: together != nil)) func runsMeanwhile() async throws {
        try await Task.sleep(for: .seconds(1))
    }

    @Test(.enabled(if: together == "here")) func crashes() async throws {
        try await Task.sleep(for: .milliseconds(200))
        fatalError("crash on purpose")
    }

    @Test(.enabled(if: together == "elsewhere")) func crashesElsewhere() async throws {
        try await crashOnAnotherThread()
    }

    @Test(.enabled(if: together == "once")) func crashesOnce() async throws {
        if mkdir(NSTemporaryDirectory() + "crashed", 0o700) == 0 {
            try await crashOnAnotherThread()
        }
    }

}

@Suite(.enabled(if: together == "all")) struct AllCrashTests {
    @Test func a() async throws { try await crashOnAnotherThread() }
    @Test func b() async throws { try await crashOnAnotherThread() }
    @Test func c() async throws { try await crashOnAnotherThread() }
    @Test func d() async throws { try await crashOnAnotherThread() }
    @Test func e() async throws { try await crashOnAnotherThread() }
    @Test func f() async throws { try await crashOnAnotherThread() }
}

@Suite(.enabled(if: together == "cut")) struct CutTests {
    @Test(.serialized, arguments: 1...5) func cases(n: Int) async throws {
        try await Task.sleep(for: .milliseconds(300))
        #expect(n != 5)
    }

    @Test func crashesFirst() async throws {
        try await Task.sleep(for: .milliseconds(100))
        fatalError("crash on purpose")
    }

    @Test(.serialized, arguments: 1...3) func crashesLater(n: Int) async throws {
        try await Task.sleep(for: .milliseconds(300))
        if n == 3 {
            fatalError("crash on purpose")
        }
    }
}

@Suite(.enabled(if: together == "timer")) @MainActor struct RunLoopTests {
    @Test func startsATimerThatCrashes() async throws {
        startTimerThatCrashes()
        try await Task.sleep(for: .seconds(2))
    }

    @Test func runsTheRunLoop() async throws {
        try await Task.sleep(for: .milliseconds(100))
        runMainRunLoop()
    }
}

private func startTimerThatCrashes() {
    Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { _ in fatalError("crash on purpose") }
}

private func runMainRunLoop() {
    RunLoop.main.run(until: .now + 1)
}

private func crashOnAnotherThread() async throws {
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
        fatalError("crash on purpose")
    }
    try await Task.sleep(for: .seconds(5))
}

@objc(RenamedTests) final class TestsWithAnotherNameInObjectiveC: XCTestCase {
    func testPasses() {}

    func testCrashes() throws {
        try XCTSkipUnless(together == "renamed")
        fatalError("crash on purpose")
    }
}

@objc(NamesakeTests) final class NamesakeTests: XCTestCase {
    static var runs = 0

    func testRunsOnce() {
        Self.runs += 1
        XCTAssertEqual(Self.runs, 1)
    }
}

@Suite("Another name") struct NamedTests {
    struct Nested {
        @Test("By its number", arguments: [1, 2]) func takes(number: Int) {}
    }
}

struct Příběhy {
    @Test func čte() {}
}

@Test func outsideOfASuite() async {
    await Task.yield()
}
