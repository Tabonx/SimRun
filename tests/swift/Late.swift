// Loaded by the program while it runs: with a conformance it has itself, and one that is new.
extension Int: @retroactive Identifiable { public var id: Int { 1 } }
extension String: @retroactive Identifiable { public var id: String { self } }
