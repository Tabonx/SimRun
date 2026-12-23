import SwiftUI

@main
struct SoloApp: App {
    @State private var store = Store()

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environment(store)
        }
    }
}
