import SwiftUI

struct StockContentView: View {
    @State private var count = 5
    var body: some View {
        VStack(spacing: 12) {
            Text("STOCK BUILD BEFORE PATCH")
                .font(.largeTitle.bold())
                .foregroundStyle(.red)
            Text("State count = \(count)")
        }
        .padding(32)
        .frame(width: 520, height: 220)
    }
}

@main
struct StockHRApp: App {
    var body: some Scene {
        WindowGroup("StockHRApp") {
            StockContentView()
        }
    }
}
