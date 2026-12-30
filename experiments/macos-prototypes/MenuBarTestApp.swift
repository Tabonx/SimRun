import SwiftUI
import AppKit

@main
struct MenuBarTestApp: App {
    @State private var statusText = "Idle"

    var body: some Scene {
        MenuBarExtra("SimRunBar", systemImage: "bolt.fill") {
            VStack(alignment: .leading, spacing: 10) {
                Text("MenuBarExtra Popover")
                    .font(.headline)
                Text("Status: \(statusText)")
                    .accessibilityIdentifier("mbStatus")
                Button("Open Website & Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("secret-test-clipboard-value", forType: .string)
                    NSWorkspace.shared.open(URL(string: "https://example.com/should-not-open-chrome")!)
                    NSApp.dockTile.badgeLabel = "42"
                    statusText = "Effects fired!"
                }
                .accessibilityIdentifier("mbActionBtn")
            }
            .padding(16)
            .frame(width: 240)
        }
        .menuBarExtraStyle(.window)
    }
}
