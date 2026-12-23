import Kit
import SwiftUI

struct BooksView: View {
    @Environment(Library.self) private var library

    var body: some View {
        VStack {
            header(library.books.count)
            ForEach(library.books, id: \.self) { book in
                Card(book)
            }
            Button("Add") {
                Task { await library.add() }
            }
            .buttonStyle(Plain())
        }
    }
}
