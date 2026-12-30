import SwiftUI
import AppKit

final class LeakedSettingsModel: NSObject {
    var retainedClosure: (() -> Void)?
    let payload = [UInt8](repeating: 7, count: 4096)
    override init() {
        super.init()
        // Deliberate retain cycle!
        retainedClosure = { _ = self.payload.count }
    }
}

final class CleanSettingsModel: NSObject {
    let payload = [UInt8](repeating: 3, count: 4096)
}

@main
struct DiagApp: App {
    @State private var openCount = 0
    @State private var currentClean: CleanSettingsModel?

    var body: some Scene {
        WindowGroup("DiagApp") {
            VStack(spacing: 12) {
                Button("Cycle Sheet (Leaks 1 Model)") {
                    _ = LeakedSettingsModel() // leaks via retain cycle!
                    currentClean = CleanSettingsModel() // previous one deallocates!
                    openCount += 1
                }
                .accessibilityIdentifier("cycleBtn")

                Button("Trigger 180ms Hitch") {
                    usleep(180_000) // simulate main-thread JSON decode / sync disk hang!
                }
                .accessibilityIdentifier("hitchBtn")

                Text("Cycles: \(openCount)")
            }
            .padding(24)
            .frame(width: 400, height: 200)
        }
        .commands {
            CommandGroup(replacing: .saveItem) {
                Button("Save Document") {}
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(true)
            }
        }
    }
}
