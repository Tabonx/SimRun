import Foundation
import Observation

@MainActor
@Observable
public final class Library {
    public private(set) var books = ["Dune", "Emma"]

    public init() {}

    public func add() async {
        await Task.yield()
        books.append(title(books.count))
    }
}

public func title(_ number: Int) -> String {
    "book \(number)"
}

public func motto() -> String {
    Bundle.module.url(forResource: "Motto", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "no motto"
}
