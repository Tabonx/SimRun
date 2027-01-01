import Kit
import SwiftUI

@main
struct DuoApp: App {
    @State private var library = Library()

    var body: some Scene {
        WindowGroup {
            TabView {
                Tab("Books", systemImage: "book") {
                    BooksView()
                }
                Tab("About", systemImage: "info") {
                    Text(about())
                }
                #if os(macOS)
                Tab("Desk", systemImage: "desktopcomputer") {
                    Desk()
                }
                #endif
            }
            .environment(library)
        }
    }
}
