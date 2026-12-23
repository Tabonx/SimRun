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
