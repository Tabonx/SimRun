import SwiftUI
import Observation

@Observable
final class LeakedPureSwiftModel {
    var title = "Leaked"
    var onUpdate: (() -> Void)?
    init() {
        // Deliberate retain cycle in a PURE Swift @Observable class (NO NSObject!)
        onUpdate = { _ = self.title }
    }
}

@Observable
final class CleanPureSwiftModel {
    var title = "Clean"
}

@main
struct PureSwiftLeakApp: App {
    @State private var cycles = 0
    @State private var activeClean: CleanPureSwiftModel?

    var body: some Scene {
        WindowGroup("PureSwiftLeakApp") {
            VStack(spacing: 12) {
                Button("Run Pure Swift Cycle") {
                    _ = LeakedPureSwiftModel()
                    activeClean = CleanPureSwiftModel()
                    cycles += 1
                }
                .accessibilityIdentifier("pureCycleBtn")
                Text("Cycles: \(cycles)")
            }
            .padding(24)
            .frame(width: 360, height: 160)
        }
    }
}
