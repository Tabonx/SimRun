import Testing
import XCTest

struct LinkedTests {
    @Test func fails() {
        Issue.record("fails on purpose")
    }

    @Test(arguments: [1, 2]) func takes(number: Int) {}

    @Test(arguments: [] as [Int]) func takesNothing(number: Int) {}
}

@Suite(.disabled("not today")) struct DisabledTests {
    @Test func isOff() {}
}

final class LegacyTests: XCTestCase {
    func testOfALinkedModule() {}
}

final class RenamedTests: XCTestCase {   // as UnitTests' TestsWithAnotherNameInObjectiveC is called there
    func testOfALinkedModule() {}
}
