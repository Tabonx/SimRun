import Testing

struct LoadedTests {
    @Test func passes() {}
}

@Test func outsideOfASuiteInALibrary() {}

extension String {
    @Test static func inASuiteOfTheSystem() {}
}
