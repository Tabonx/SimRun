import Kit
import SwiftUI
import Words

struct BooksView: View {
    @Environment(Library.self) private var library

    var body: some View {
        VStack {
            Text(greeting())
            Text(motto())
            header(library.books.count)
            ForEach(library.books, id: \.self) { book in
                Card(book)
            }
            Button("Add") {
                Task { await library.add() }
            }
            .buttonStyle(Plain())
        }
        .padding(margin())
    }
}
