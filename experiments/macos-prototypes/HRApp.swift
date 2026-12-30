import SwiftUI
import AppKit

struct ContentView: View {
    @State private var counter = 7

    var body: some View {
        VStack(spacing: 16) {
            Text(bannerText())
                .font(.largeTitle.bold())
                .foregroundStyle(bannerColor())
            Text("State preserved: counter = \(counter)")
                .font(.title3)
            Button("Bump") { counter += 1 }
        }
        .padding(32)
        .frame(width: 520, height: 260)
    }

    func bannerText() -> String {
        "BEFORE HOT RELOAD"
    }

    func bannerColor() -> Color {
        .secondary
    }
}

@main
struct HRApp: App {
    var body: some Scene {
        WindowGroup("HRApp") {
            ContentView()
        }
    }
}
